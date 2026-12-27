import XCTest
import AVFoundation
import WebKit
@testable import Verso

/// Vorlesen und Transkription.
@MainActor
final class SpeechTests: XCTestCase {

    // MARK: Satzteilung

    func testSentenceSplittingKeepsAbbreviationsAndFormulas() {
        let german = SentenceSplitter.split("Prof. Dr. Meier erklärt das z.B. am 3. Oktober. Dann folgt der Rest, vgl. Abb. 2.")
        XCTAssertEqual(german.count, 2, "Abkürzungen und Datum beenden keinen Satz: \(german)")
        let english = SentenceSplitter.split("Mr. Smith arrived, e.g. at noon. Then he left.")
        XCTAssertEqual(english.count, 2, "\(english)")
        // („damit b.“ wäre eine Initiale und würde absichtlich zusammengefügt.)
        let formula = SentenceSplitter.split("Es gilt $a = 1.5$ und damit ist alles klar. Neuer Satz.")
        XCTAssertEqual(formula.count, 2, "Punkt in der Formel trennt nicht: \(formula)")
    }

    // MARK: Formeln

    func testFormulaRules() {
        let simple = FormulaSpeaker.speak("Die Formel $E = mc^2$ gilt.", mode: .simple, language: .de)
        XCTAssertTrue(simple.contains("gleich"), simple)
        XCTAssertTrue(simple.contains("Quadrat"), simple)
        XCTAssertFalse(simple.contains("$"))
        XCTAssertEqual(FormulaSpeaker.speak("Wert: $\\frac{a}{b}$.", mode: .simple, language: .de), "Wert: a durch b.")
        XCTAssertEqual(FormulaSpeaker.speak("Ratio \\(\\frac{a}{b}\\).", mode: .simple, language: .en), "Ratio a over b.")
        XCTAssertEqual(FormulaSpeaker.speak("Die Formel $x^2$ gilt.", mode: .skip, language: .de), "Die Formel gilt.")
        XCTAssertEqual(FormulaSpeaker.speak("Kostet 5 $ und 3 $ mehr.", mode: .simple, language: .de), "Kostet 5 $ und 3 $ mehr.",
                       "Geldbeträge sind keine Formeln")
    }

    // MARK: Vorbereitung und Sprache je Absatz

    func testPreparerStripsMarkdownAndAnnouncesCodeAndTables() {
        let markdown = """
        ## Glykolyse

        Die **Glykolyse** läuft im [Zytosol](https://example.org) ab [W1]. Sie liefert Energie für die Zelle.

        ```python
        print("x")
        ```

        | A | B |
        |---|---|
        | 1 | 2 |

        - Erster Punkt
        - Zweiter Punkt
        """
        let segments = ReadAloudPreparer.segments(from: markdown, fixedLanguage: .de, fallback: .de, formulaMode: .simple)
        let spoken = segments.map(\.spoken)
        XCTAssertEqual(spoken.first, "Glykolyse")
        XCTAssertTrue(spoken.contains("Die Glykolyse läuft im Zytosol ab."), "\(spoken)")
        XCTAssertTrue(spoken.contains("Codeblock übersprungen."))
        XCTAssertTrue(spoken.contains("Hier steht eine Tabelle."))
        XCTAssertTrue(spoken.contains("Erster Punkt"))
        XCTAssertFalse(spoken.joined().contains("print"), "Code wird nicht vorgelesen")
        XCTAssertEqual(segments.map(\.index), Array(0..<segments.count))
    }

    func testLanguagePerParagraph() {
        let markdown = """
        Die Glykolyse ist ein Stoffwechselweg, der Glucose in Pyruvat umwandelt und dabei Energie gewinnt.

        Glycolysis is a metabolic pathway that converts glucose into pyruvate and releases energy.

        Kurz.
        """
        let segments = ReadAloudPreparer.segments(from: markdown, fixedLanguage: nil, fallback: .de, formulaMode: .skip)
        XCTAssertEqual(segments.map(\.language), [.de, .en, .en], "kurzer Absatz erbt die vorige Sprache")
        let fixed = ReadAloudPreparer.segments(from: markdown, fixedLanguage: .fr, fallback: .de, formulaMode: .skip)
        XCTAssertTrue(fixed.allSatisfy { $0.language == .fr })
        XCTAssertEqual(SpeechLanguageDetector.detect("ok", previous: nil, fallback: .en), .en)
    }

    // MARK: Silben und Wortzeiten

    func testSyllableEstimate() {
        XCTAssertEqual(SyllableEstimator.syllables(in: "Haus"), 1)
        XCTAssertEqual(SyllableEstimator.syllables(in: "Glykolyse"), 4)
        XCTAssertEqual(SyllableEstimator.syllables(in: "Energieträger"), 5)
        XCTAssertEqual(SyllableEstimator.syllables(in: "2026"), 4, "Ziffern zählen einzeln")
        let starts = SyllableEstimator.wordStarts(words: ["Die", "Glykolyse", "läuft"], duration: 3)
        XCTAssertEqual(starts.count, 3)
        XCTAssertEqual(starts[0], 0)
        XCTAssertTrue(starts[1] < starts[2] && starts[2] < 3)
        XCTAssertGreaterThan(starts[2] - starts[1], starts[1] - starts[0], "längeres Wort dauert länger")
    }

    // MARK: Zeitleiste ↔ Satz und Wort

    func testTimelinePositionsAndWords() {
        let line = ReadAloudTimeline(durations: [2, 3, nil])
        XCTAssertEqual(line.total, 2 + 3 + ReadAloudTimeline.estimate)
        XCTAssertEqual(line.start(of: 2), 5)
        XCTAssertEqual(line.position(at: 1).index, 0)
        XCTAssertEqual(line.position(at: 2.5).index, 1)
        XCTAssertEqual(line.position(at: 2.5).offset, 0.5, accuracy: 0.001)
        XCTAssertEqual(line.position(at: 999).index, 2, "über das Ende hinaus: letzter Satz")
        XCTAssertEqual(line.position(at: -3).index, 0)
        XCTAssertEqual(ReadAloudTimeline.wordIndex(at: 0.7, starts: [0, 0.5, 1.0]), 1)
        XCTAssertEqual(ReadAloudTimeline.wordIndex(at: 5, starts: [0, 0.5, 1.0]), 2)
        XCTAssertEqual(ReadAloudTimeline.wordIndex(at: 1, starts: []), 0)
    }

    // MARK: Speicher

    func testCacheIsDroppedOnChatSwitchAndTrimmed() {
        var cache = ReadAloudCache()
        let session = UUID(), other = UUID()
        let a = UUID(), b = UUID()
        let segment = ReadAloudSegment(index: 0, spoken: "Hallo", display: "Hallo", language: .de)
        cache.switchSession(session)
        var old = ReadAloudMessageAudio(segments: [segment])
        old.audio[0] = SynthesizedAudio(samples: Array(repeating: 0, count: 1_000), sampleRate: 24_000)
        old.lastUsed = Date(timeIntervalSinceNow: -60)
        var current = ReadAloudMessageAudio(segments: [segment])
        current.audio[0] = SynthesizedAudio(samples: Array(repeating: 0, count: 1_000), sampleRate: 24_000)
        cache[a] = old
        cache[b] = current
        cache.trim(keeping: b, limit: 0.05)
        XCTAssertNil(cache[a], "älteste Nachricht fällt zuerst")
        XCTAssertNotNil(cache[b], "die laufende bleibt")
        cache.switchSession(session)
        XCTAssertNotNil(cache[b], "gleicher Chat: nichts verwerfen")
        cache.switchSession(other)
        XCTAssertNil(cache[b], "anderer Chat: alles verwerfen")
    }

    func testStartOrderLeadAndSplit() {
        // Erst rund um die Startstelle, dann der Rest.
        XCTAssertEqual(ReadAloudPreparer.order(from: 5, count: 12), [5, 6, 7, 8, 4, 3, 9, 10, 11, 0, 1, 2])
        XCTAssertEqual(ReadAloudPreparer.order(from: 0, count: 2), [0, 1])
        // Schnelle Stimme: ein Satz reicht. Langsamer als Echtzeit: Vorlauf nötig.
        XCTAssertTrue(ReadAloudLead.isEnough(ahead: 3, missing: [4, 4, 4], factor: 5, speed: 1))
        XCTAssertFalse(ReadAloudLead.isEnough(ahead: 0.5, missing: [6], factor: 5, speed: 1), "kurzer Anfang, langer zweiter Satz")
        XCTAssertFalse(ReadAloudLead.isEnough(ahead: 3, missing: [4, 4, 4], factor: 0.8, speed: 1))
        XCTAssertTrue(ReadAloudLead.isEnough(ahead: 0, missing: [], factor: 1, speed: 2))
        // „Sofort“: Der Startsatz zerfällt am ersten Komma, das Gesagte bleibt vollständig.
        let text = "Die Glykolyse baut Glucose im Zytosol ab, wobei zwei Moleküle Pyruvat entstehen. Kurz."
        let whole = ReadAloudPreparer.segments(from: text, fixedLanguage: .de, fallback: .de, formulaMode: .simple)
        let split = ReadAloudPreparer.splittingStart(whole, at: 0)
        XCTAssertEqual(split.map(\.spoken), ["Die Glykolyse baut Glucose im Zytosol ab,", "wobei zwei Moleküle Pyruvat entstehen.", "Kurz."])
        XCTAssertEqual(split.map(\.index), [0, 1, 2])
        XCTAssertEqual(ReadAloudPreparer.splittingStart(whole, at: 1), whole)
    }

    func testLongMessageEvictsPlayedSentencesFirst() {
        var cache = ReadAloudCache()
        let id = UUID()
        let segment = ReadAloudSegment(index: 0, spoken: "a", display: "a", language: .de)
        var entry = ReadAloudMessageAudio(segments: Array(repeating: segment, count: 30))
        for index in 0..<12 { entry.audio[index] = SynthesizedAudio(samples: [0], sampleRate: 24_000) }
        cache[id] = entry
        XCTAssertEqual(cache.evict(in: id, playing: 8, for: 12), 0, "Gehörtes zuerst")
        XCTAssertNil(cache.evict(in: id, playing: 8, for: 2), "nichts nachholen, was weit zurückliegt")
        XCTAssertEqual(cache.evict(in: id, playing: 1, for: 2), 11, "nach dem Zurückspringen weicht, was am weitesten voraus liegt")
        XCTAssertNil(cache.evict(in: id, playing: 1, for: 10))
    }

    func testControllerDropsAudioWhenChatChanges() {
        let controller = ReadAloudController.shared
        controller.sessionChanged(to: UUID())
        XCTAssertFalse(controller.isActive)
        XCTAssertEqual(controller.timeline.count, 0)
    }

    // MARK: Einstellungen und Konto

    func testVoiceIdsSettingsAndAccessStates() throws {
        let voice = SpeechVoice(engine: .phonon40m, language: .de, name: "Henrik", displayName: "Henrik")
        let parsed = try XCTUnwrap(SpeechVoice.parse(voice.id))
        XCTAssertEqual(parsed.engine, .phonon40m)
        XCTAssertEqual(parsed.language, .de)
        XCTAssertEqual(parsed.name, "Henrik")
        XCTAssertNil(SpeechVoice.parse("kaputt"))

        let decoded = try JSONDecoder().decode(ReadAloudSettings.self, from: Data(#"{"speed": 9}"#.utf8))
        XCTAssertEqual(decoded.speed, 2, "Tempo begrenzt")
        XCTAssertEqual(decoded.formulaMode, .simple)
        XCTAssertNil(decoded.fixedLanguage)

        XCTAssertEqual(HuggingFaceAccount.accessState(statusCode: 200, hasToken: true), .granted)
        XCTAssertEqual(HuggingFaceAccount.accessState(statusCode: 401, hasToken: false), .signedOut)
        XCTAssertEqual(HuggingFaceAccount.accessState(statusCode: 401, hasToken: true), .termsRequired)
        XCTAssertEqual(HuggingFaceAccount.accessState(statusCode: 403, hasToken: true), .termsRequired)
        XCTAssertEqual(HuggingFaceAccount.accessState(statusCode: 500, hasToken: true), .unreachable)
    }

    func testModelPathsAndMarkers() throws {
        XCTAssertFalse(SpeechModelPaths.isInstalled(.supertonic3), "Testdaten ohne Modelle")
        let directory = SpeechModelPaths.pocket(.de)
        defer { try? FileManager.default.removeItem(at: directory) }
        try SpeechModelPaths.writeMarker(directory, version: "test")
        XCTAssertTrue(SpeechModelPaths.isInstalled(.pocket, language: .de))
        XCTAssertTrue(SpeechModelPaths.isInstalled(.pocket), "ein Sprachpaket genügt für die Karte")
        XCTAssertFalse(SpeechModelPaths.isInstalled(.pocket, language: .fr))
        XCTAssertEqual(SpeechModelPaths.installedLanguages(.pocket), [.de])
        XCTAssertEqual(SpeechModelPaths.phononKey(.phonon31m, .en), "en-31m")
        XCTAssertNotNil(SpeechModelInstaller.exporterURL, "Exporter liegt in Contents/MacOS")
    }

    // MARK: Transkription

    func testTranscriptSectionsAndMarkdown() {
        let words: [(String, TimeInterval)] = [("Erster", 0), ("Satz.", 1), ("Zweiter", 70), ("Satz", 71), ("endet.", 72)]
        let sections = TranscriptionService.sections(from: words, length: 60)
        XCTAssertEqual(sections.map(\.text), ["Erster Satz. Zweiter Satz endet."], "erst nach 60 s und am Satzende trennen")
        let split = TranscriptionService.sections(from: words, length: 0.5)
        XCTAssertEqual(split.map(\.text), ["Erster Satz.", "Zweiter Satz endet."])
        XCTAssertEqual(split.map(\.start), [0, 70])
        let markdown = TranscriptionService.markdown(fileName: "Vorlesung.m4a", sections: split)
        XCTAssertTrue(markdown.contains("[01:10]"))
        XCTAssertTrue(markdown.contains("Vorlesung.m4a"))
    }

    // MARK: Standardstimme von macOS

    /// Ohne gewählte Stimme darf nie eine Spaß- oder Roboterstimme vorlesen, solange es eine natürliche gibt.
    func testNaturalMacVoicesComeFirst() async {
        await AppleVoiceCache.shared.load()
        func rank(_ novelty: Bool, _ id: String, _ quality: Int, _ standard: Bool = false) -> Int {
            AppleSpeechEngine.rank(isNovelty: novelty, identifier: id, quality: quality, isSystemDefault: standard)
        }
        let natural = rank(false, "com.apple.voice.compact.en-US.Samantha", 1)
        XCTAssertLessThan(natural, rank(false, "com.apple.eloquence.en-US.Shelley", 1, true))
        XCTAssertLessThan(natural, rank(true, "com.apple.speech.synthesis.voice.Zarvox", 1))
        XCTAssertLessThan(rank(false, "com.apple.voice.premium.de-DE.Anna", 3), rank(false, "com.apple.voice.compact.de-DE.Anna", 1, true),
                          "bessere Qualität geht vor")
        for language in SpeechLanguage.allCases {
            let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(language.localePrefix) }
            let hasNatural = voices.contains { !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.identifier.contains("eloquence")
                && !$0.identifier.contains("speech.synthesis.voice") }
            guard hasNatural, let first = AppleSpeechEngine.voices(language).first else { continue }
            XCTAssertFalse(first.name.contains("eloquence") || first.name.contains("speech.synthesis.voice"), "\(language): \(first.displayName)")
            print("Standardstimme \(language.rawValue): \(first.displayName)")
        }
    }

    // MARK: Hörprobe (macOS-Stimme) und Audiodatei lesen

    func testAppleVoiceSampleWritesWavAndMeasuresSpeed() async throws {
        await AppleVoiceCache.shared.load()
        guard let voice = AppleSpeechEngine.voices(.de).first ?? AppleSpeechEngine.voices(.en).first else {
            throw XCTSkip("keine macOS-Stimme installiert")
        }
        let engine = AppleSpeechEngine()
        let start = Date()
        let audio = try await engine.synthesize("Die Glykolyse läuft im Zytosol ab.", voice: voice.name, language: voice.language, speed: 1)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertGreaterThan(audio.duration, 0.5)
        if let words = audio.wordStarts { XCTAssertFalse(words.isEmpty) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("verso-sample-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.writeWav(audio, to: url)
        XCTAssertGreaterThan((try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0, 1_000)
        let factor = audio.duration / max(elapsed, 0.001)
        print("Echtzeitfaktor macOS-Stimme: \(String(format: "%.1f", factor))x")

        // Die Datei lässt sich für die Transkription als 16 kHz mono lesen.
        let samples = try await TranscriptionService.samples(from: url)
        XCTAssertEqual(Double(samples.count) / 16_000, audio.duration, accuracy: 0.2)

        // Transkription nur, wenn Parakeet in den Testdaten liegt (Download ~0,5 GB).
        guard SpeechModelPaths.isInstalled(.parakeet) else { return }
        let text = try await TranscriptionService.shared.transcribe(samples: samples)
        XCTAssertTrue(text.lowercased().contains("glykolyse") || text.lowercased().contains("zytosol"), text)
    }

    /// Hörprobe je installierter Engine: nur mit `TEST_RUNNER_VERSO_SPEECH_MODELS=<models-Ordner>`
    /// (die Modelle sind zu groß für jeden Testlauf). Schreibt WAV-Dateien und misst den Echtzeitfaktor.
    func testInstalledEnginesSpeakGerman() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let source = environment["VERSO_SPEECH_MODELS"], !source.isEmpty else {
            throw XCTSkip("VERSO_SPEECH_MODELS nicht gesetzt")
        }
        let root = SpeechModelPaths.root
        try? FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: URL(fileURLWithPath: source))
        defer { try? FileManager.default.removeItem(at: root) }
        let out = URL(fileURLWithPath: environment["VERSO_SPEECH_OUT"] ?? NSTemporaryDirectory(), isDirectory: true)
        var tested: [String] = []
        for engine in [SpeechEngineID.phonon40m, .supertonic3, .pocket, .kokoro] {
            let language: SpeechLanguage = engine == .kokoro ? .en : .de
            guard let voice = SpeechEngineHost.shared.voices(language).first(where: { $0.engine == engine }) else { continue }
            let text = ReadAloudSettingsView.sampleText(language)
            _ = try await SpeechEngineHost.shared.synthesize(text, voice: voice, speed: 1)   // Laden
            let start = Date()
            let audio = try await SpeechEngineHost.shared.synthesize(text, voice: voice, speed: 1)
            let factor = audio.duration / max(Date().timeIntervalSince(start), 0.001)
            XCTAssertGreaterThan(audio.duration, 1, "\(engine.rawValue) liefert Audio")
            try Self.writeWav(audio, to: out.appendingPathComponent("verso-\(engine.rawValue).wav"))
            print("Hörprobe \(engine.rawValue) (\(voice.displayName)): \(String(format: "%.1f", audio.duration)) s, Echtzeitfaktor \(String(format: "%.1f", factor))x")
            tested.append(engine.rawValue)
            await SpeechEngineHost.shared.unload(engine)
        }
        XCTAssertFalse(tested.isEmpty, "keine Engine im Modellordner gefunden")
    }

    /// Parakeet laden (über den echten Installer) und eine kurze Datei transkribieren: nur mit
    /// `TEST_RUNNER_VERSO_SPEECH_MODELS` und `TEST_RUNNER_VERSO_TRANSCRIBE_FILE=<wav>`.
    func testParakeetInstallAndTranscribeFile() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let source = environment["VERSO_SPEECH_MODELS"], let file = environment["VERSO_TRANSCRIBE_FILE"] else {
            throw XCTSkip("VERSO_SPEECH_MODELS/VERSO_TRANSCRIBE_FILE nicht gesetzt")
        }
        let root = SpeechModelPaths.root
        try? FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: URL(fileURLWithPath: source))
        defer { try? FileManager.default.removeItem(at: root) }
        if !SpeechModelPaths.isInstalled(.parakeet) {
            try await SpeechModelInstaller.install(.parakeet, language: nil) { _, _ in }
        }
        XCTAssertTrue(SpeechModelPaths.isInstalled(.parakeet))
        let samples = try await TranscriptionService.samples(from: URL(fileURLWithPath: file))
        let start = Date()
        let text = try await TranscriptionService.shared.transcribe(samples: samples)
        let report = "Transkript (\(String(format: "%.1f", Date().timeIntervalSince(start))) s): \(text)"
        print(report)
        if let out = environment["VERSO_SPEECH_OUT"] {
            try? report.write(toFile: out + "/transcript.txt", atomically: true, encoding: .utf8)
        }
        XCTAssertTrue(text.lowercased().contains("glykolyse") || text.lowercased().contains("glucose"), text)
        await TranscriptionService.shared.unload()
    }

    /// Stimmen-Prüflauf: lädt fehlende Modelle über den echten Installer, spricht je Engine und Sprache
    /// den Beispielsatz und lässt ihn von Parakeet zurückschreiben. Nur mit
    /// `TEST_RUNNER_VERSO_SPEECH_MODELS=<Ordner>` und `TEST_RUNNER_VERSO_VOICE_ROUNDTRIP=1` (lädt bis zu 2 GB).
    func testVoiceRoundTrip() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let source = environment["VERSO_SPEECH_MODELS"], !source.isEmpty,
              environment["VERSO_VOICE_ROUNDTRIP"] != nil else {
            throw XCTSkip("VERSO_SPEECH_MODELS/VERSO_VOICE_ROUNDTRIP nicht gesetzt")
        }
        let root = SpeechModelPaths.root
        try? FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: URL(fileURLWithPath: source))
        defer { try? FileManager.default.removeItem(at: root) }
        let out = URL(fileURLWithPath: environment["VERSO_SPEECH_OUT"] ?? NSTemporaryDirectory(), isDirectory: true)
        var report: [String] = []
        func note(_ line: String) {
            report.append(line)
            print("PRÜFLAUF \(line)")
            try? report.joined(separator: "\n").write(to: out.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        }

        var wanted: [(SpeechModelID, SpeechLanguage?)] = [(.parakeet, nil), (.supertonic3, nil), (.phonon31m, nil), (.kokoro, nil)]
        wanted += SpeechModelID.pocket.languages.map { (.pocket, $0) }
        // Zusammen über 4 GB: nur auf ausdrücklichen Wunsch laden, sonst prüfen, was da ist.
        if environment["VERSO_VOICE_DOWNLOAD"] == nil { wanted = [] }
        // Auswahl statt allem, z. B. „kokoro,pocket/de“.
        let chosen = environment["VERSO_VOICE_SET"].map { Set($0.split(separator: ",").map(String.init)) }
        if let chosen {
            wanted = chosen.compactMap { item in
                let parts = item.split(separator: "/").map(String.init)
                return SpeechModelID(rawValue: parts[0]).map { ($0, parts.count > 1 ? SpeechLanguage(rawValue: parts[1]) : nil) }
            } + [(.parakeetUltra, nil)]
        }
        // Laden hängt am Netz: gleichzeitig. Gemessen wird danach einzeln.
        await withTaskGroup(of: (String, String?).self) { group in
            for (model, language) in wanted where !SpeechModelPaths.isInstalled(model, language: language) {
                group.addTask {
                    let start = Date()
                    let label = "\(model.rawValue) \(language?.rawValue ?? "")"
                    do {
                        try await SpeechModelInstaller.install(model, language: language) { _, _ in }
                        let bytes = SpeechModelPaths.directories(for: model, language: language).reduce(0) { $0 + SpeechModelPaths.size(of: $1) }
                        return ("geladen \(label): \(bytes / 1_000_000) MB in \(Int(Date().timeIntervalSince(start))) s", nil)
                    } catch {
                        return ("FEHLER beim Laden \(label): \(error)", "\(label): \(error)")
                    }
                }
            }
            for await (line, failure) in group {
                note(line)
                if let failure { XCTFail(failure) }
            }
        }

        for engine in SpeechEngineID.allCases {
            for language in SpeechLanguage.allCases {
                // Alle eigenen Stimmen der Engine, bei macOS nur die beste.
                var voices = SpeechEngineHost.shared.voices(language).filter { $0.engine == engine }
                if engine == .apple { voices = Array(voices.prefix(1)) }
                if let chosen, !chosen.contains(engine.rawValue), !chosen.contains("\(engine.rawValue)/\(language.rawValue)") { continue }
                for (index, voice) in voices.enumerated() {
                    let text = ReadAloudSettingsView.sampleText(language)
                    let label = "\(engine.rawValue) \(language.rawValue) \(voice.displayName)"
                    do {
                        let cold = Date()
                        var audio = try await SpeechEngineHost.shared.synthesize(text, voice: voice, speed: 1)
                        let coldSeconds = Date().timeIntervalSince(cold)
                        let warm = Date()
                        if index == 0 { audio = try await SpeechEngineHost.shared.synthesize(text, voice: voice, speed: 1) }
                        let seconds = index == 0 ? Date().timeIntervalSince(warm) : coldSeconds
                        let peak = audio.samples.reduce(Float(0)) { max($0, abs($1)) }
                        if index == 0 {
                            try Self.writeWav(audio, to: out.appendingPathComponent("\(engine.rawValue)-\(language.rawValue).wav"))
                        }
                        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString).wav")
                        defer { try? FileManager.default.removeItem(at: url) }
                        try Self.writeWav(audio, to: url)
                        let heard = try await TranscriptionService.shared.transcribe(samples: TranscriptionService.samples(from: url))
                        let share = Self.wordOverlap(text, heard)
                        note("\(label): \(String(format: "%.1f s, erster Satz %.1f s, %.1fx Echtzeit, Pegel %.2f, Wörter %.0f %%", audio.duration, coldSeconds, audio.duration / max(seconds, 0.001), peak, share * 100)) | \(heard)")
                        XCTAssertGreaterThan(peak, 0.02, "\(label) ist stumm")
                        XCTAssertLessThanOrEqual(peak, 1.0, "\(label) übersteuert")
                        XCTAssertGreaterThan(share, 0.6, "\(label) unverständlich: \(heard)")
                    } catch {
                        note("FEHLER \(label): \(error)")
                        XCTFail("\(label): \(error)")
                    }
                }
            }
            await SpeechEngineHost.shared.unload(engine)
        }
        await TranscriptionService.shared.unload()
    }

    /// Anteil der Wörter des Vorlagentexts, die im Transkript vorkommen (ohne Groß-/Kleinschreibung und Akzente).
    static func wordOverlap(_ expected: String, _ heard: String) -> Double {
        func words(_ text: String) -> [String] {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        }
        let wanted = words(expected), got = Set(words(heard))
        return wanted.isEmpty ? 0 : Double(wanted.filter(got.contains).count) / Double(wanted.count)
    }

    /// Markierung in der gerenderten Nachricht: Sätze finden, Satz und Wort markieren.
    func testHighlightScriptFindsSentencesAndWords() async throws {
        guard let (html, resources) = MarkdownWebView.bundleURLs() else { throw XCTSkip("Renderer nicht im Bundle") }
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(WKUserScript(source: ReadAloudHighlighter.script,
                                                                injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: config)
        let loaded = LoadWaiter()
        webView.navigationDelegate = loaded
        webView.loadFileURL(html, allowingReadAccessTo: resources)
        try await loaded.wait()
        let markdown = "Die **Glykolyse** läuft im Zytosol ab. Sie liefert zwei ATP.\n\n```\ncode()\n```"
        let json = String(data: try JSONEncoder().encode(markdown), encoding: .utf8)!
        _ = try await webView.evaluateJavaScript("updateContent(\(json), 1); true")
        try await Task.sleep(nanoseconds: 400_000_000)
        let segments = ReadAloudPreparer.segments(from: markdown, fixedLanguage: .de, fallback: .de, formulaMode: .simple)
        let probes = String(data: try JSONEncoder().encode(segments.map(\.display)), encoding: .utf8)!
        _ = try await webView.evaluateJavaScript("versoReader.prepare(\(probes)); versoReader.show(1, 1); true")
        let state = try await webView.evaluateJavaScript("versoReader.current()") as? String ?? ""
        let object = try JSONSerialization.jsonObject(with: Data(state.utf8)) as? [String: Any] ?? [:]
        let spans = object["spans"] as? [Any] ?? []
        XCTAssertEqual(spans.count, segments.count)
        XCTAssertFalse(spans[0] is NSNull, "erster Satz gefunden")
        XCTAssertTrue(spans.last is NSNull, "Codeblock hat keinen sichtbaren Satz")
        XCTAssertEqual(object["sentence"] as? String, "Sie liefert zwei ATP")
        XCTAssertEqual(object["word"] as? String, "liefert", "zweites Wort des zweiten Satzes")
    }

    /// Satz mit Formeln: ganz markiert (auch das letzte Wort), Wörter danach nicht verschoben.
    func testHighlightCoversSentenceWithFormulas() async throws {
        guard let (html, resources) = MarkdownWebView.bundleURLs() else { throw XCTSkip("Renderer nicht im Bundle") }
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(WKUserScript(source: ReadAloudHighlighter.script,
                                                                injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: config)
        let loaded = LoadWaiter()
        webView.navigationDelegate = loaded
        webView.loadFileURL(html, allowingReadAccessTo: resources)
        try await loaded.wait()
        let markdown = "Eine Hemmung erhöht $K_M$, lässt $V_{max}$ aber gleich."
        let json = String(data: try JSONEncoder().encode(markdown), encoding: .utf8)!
        _ = try await webView.evaluateJavaScript("updateContent(\(json), 1); true")
        try await Task.sleep(nanoseconds: 400_000_000)
        let segment = try XCTUnwrap(ReadAloudPreparer.segments(from: markdown, fixedLanguage: .de, fallback: .de, formulaMode: .simple).first)
        let probes = String(data: try JSONEncoder().encode([segment.display]), encoding: .utf8)!
        let last = segment.displayWord(forSpoken: segment.words.count - 1)
        _ = try await webView.evaluateJavaScript("versoReader.prepare(\(probes)); versoReader.show(0, 0); versoReader.show(0, \(last)); true")
        let state = try await webView.evaluateJavaScript("versoReader.current()") as? String ?? ""
        let object = try JSONSerialization.jsonObject(with: Data(state.utf8)) as? [String: Any] ?? [:]
        XCTAssertEqual(object["word"] as? String, "gleich")
        XCTAssertTrue((object["sentence"] as? String ?? "").hasSuffix("gleich"), "Satz reicht bis zum letzten Wort")
        _ = try await webView.evaluateJavaScript("versoReader.clear(); true")
        let cleared = try await webView.evaluateJavaScript("versoReader.current()") as? String ?? ""
        XCTAssertTrue(cleared.contains("\"word\":null"), "nach dem Ende ist nichts mehr markiert")
    }

    func testSpokenAndVisibleWordsMatchAcrossFormulas() {
        let segment = ReadAloudSegment(index: 0, spoken: "Sie erhöht K M , lässt V max aber gleich.",
                                       display: "Sie erhöht , lässt  aber gleich.", language: .de)
        XCTAssertEqual(segment.displayWord(forSpoken: 0), 0)
        XCTAssertEqual(segment.displayWord(forSpoken: 3), 1, "Formel: Markierung bleibt auf dem Wort davor")
        XCTAssertEqual(segment.displayWord(forSpoken: 5), 2, "lässt")
        XCTAssertEqual(segment.displayWord(forSpoken: 9), 4, "gleich")
        XCTAssertEqual(segment.spokenWord(forDisplay: 4), 9)
        XCTAssertEqual(segment.spokenWord(forDisplay: 1), 1)
        let empty = ReadAloudSegment(index: 0, spoken: "Hier steht eine Tabelle.", display: "", language: .de)
        XCTAssertEqual(empty.displayWord(forSpoken: 2), 0)
    }

    /// Verbindungsabbruch beim Laden eines Modells: neuer Versuch statt Fehler.
    func testDownloadSurvivesLostConnection() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FlakyURLProtocol.self]
        let session = URLSession(configuration: config)
        let request = URLRequest(url: URL(string: "https://stub.invalid/model.gguf")!)
        FlakyURLProtocol.failures = 2
        let (file, _) = try await HuggingFaceAccount.resumingDownload(request, session: session, pause: .zero)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "modell")
        FlakyURLProtocol.failures = 9
        do {
            _ = try await HuggingFaceAccount.resumingDownload(request, session: session, attempts: 3, pause: .zero)
            XCTFail("Fehler erwartet")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost)
            XCTAssertEqual(FlakyURLProtocol.failures, 6, "genau drei Versuche")
        }
    }

    static func writeWav(_ audio: SynthesizedAudio, to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: audio.sampleRate, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(audio.samples.count))!
        buffer.frameLength = AVAudioFrameCount(audio.samples.count)
        audio.samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: audio.samples.count) }
        try file.write(from: buffer)
    }
}

/// Bricht die ersten `failures` Anfragen mit „Verbindung verloren“ ab.
private final class FlakyURLProtocol: URLProtocol {
    nonisolated(unsafe) static var failures = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if Self.failures > 0 {
            Self.failures -= 1
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("modell".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Wartet auf das Laden einer Seite.
@MainActor
final class LoadWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?
    private var done = false

    func wait() async throws {
        if done { return }
        try await withCheckedThrowingContinuation { continuation = $0 }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        done = true
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}
