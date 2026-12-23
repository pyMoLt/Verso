import AVFoundation
import Combine
import XCTest
@testable import Verso

/// Übernahme vorhandener Modelle, Stimmenkatalog und Erkenner.
@MainActor
final class SpeechAdoptionTests: XCTestCase {
    func testCatalogCoversEveryLanguageAndPlaysSamples() {
        for language in SpeechLanguage.allCases {
            let entries = VoiceCatalog.entries(language)
            XCTAssertEqual(Set(entries.map(\.id)).count, entries.count, "doppelte Stimme in \(language)")
            XCTAssertGreaterThan(entries.filter(\.isRecommended).count, 2, "\(language)")
            // Phonon, Pocket und Kokoro sind ohne Modell anhörbar, Supertonic mindestens die empfohlenen Stimmen.
            for entry in entries where [.phonon40m, .pocket, .kokoro].contains(entry.voice.engine) || (entry.voice.engine == .supertonic3 && entry.isRecommended) {
                XCTAssertNotNil(VoiceCatalog.sampleURL(entry.voice), entry.id)
            }
        }
        XCTAssertTrue(VoiceCatalog.entries(.de).contains { $0.voice.displayName == "Nele" })
    }

    func testAdoptsModelFromOtherAppWithoutDownload() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("adopt-\(UUID().uuidString)")
        let source = base.appendingPathComponent("FluidAudio/Models/nemotron-multilingual/latin/1120ms")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("encoder.mlmodelc"), withIntermediateDirectories: true)
        for name in ["metadata.json", "tokenizer.json"] { try "{}".write(to: source.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        SpeechModelSources.baseOverride = base
        defer { SpeechModelSources.baseOverride = nil; try? FileManager.default.removeItem(at: base); try? FileManager.default.removeItem(at: SpeechModelPaths.nemotron) }
        XCTAssertNil(SpeechModelSources.find(.supertonic3, language: nil))
        XCTAssertNotNil(SpeechModelSources.find(.nemotron, language: nil))
        try await SpeechModelInstaller.install(.nemotron, language: nil) { _, _ in }
        XCTAssertTrue(SpeechModelPaths.isInstalled(.nemotron))
        XCTAssertNotNil(SpeechModelPaths.nemotronModels)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent("metadata.json").path), "Original bleibt")
        XCTAssertEqual(TranscriptionService.active(preferred: .parakeet), .nemotron, "nicht geladene Wahl fällt auf den geladenen zurück")
    }

    /// Einmal von selbst übernehmen; danach nie wieder (gelöscht bleibt gelöscht).
    func testAdoptsLocalModelsOnlyOnce() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("once-\(UUID().uuidString)")
        let source = base.appendingPathComponent("FluidAudio/Models/nemotron-multilingual/latin/1120ms")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("encoder.mlmodelc"), withIntermediateDirectories: true)
        for name in ["metadata.json", "tokenizer.json"] { try "{}".write(to: source.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let marker = SpeechModelPaths.root.appendingPathComponent(".adopted-transcription")
        try? FileManager.default.removeItem(at: marker)
        SpeechModelSources.baseOverride = base
        defer { SpeechModelSources.baseOverride = nil; try? FileManager.default.removeItem(at: base); try? FileManager.default.removeItem(at: SpeechModelPaths.nemotron) }
        let store = SpeechModelStore.shared
        store.adoptLocalModels(speaking: false, transcription: true, language: .de)
        for _ in 0..<50 where !SpeechModelPaths.isInstalled(.nemotron) { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertTrue(SpeechModelPaths.isInstalled(.nemotron))
        await store.remove(.nemotron)
        store.adoptLocalModels(speaking: false, transcription: true, language: .de)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertFalse(SpeechModelPaths.isInstalled(.nemotron))
    }

    func testOldSettingsGetAudioSwitchedOnOnce() throws {
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(PersistedSettings.defaults)) as? [String: Any])
        old["readAloudEnabled"] = false; old["transcriptionEnabled"] = false; old["audioIntroduced"] = nil
        var settings = try JSONDecoder().decode(PersistedSettings.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertTrue(settings.readAloudEnabled && settings.transcriptionEnabled)
        settings.readAloudEnabled = false
        let again = try JSONDecoder().decode(PersistedSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertFalse(again.readAloudEnabled, "danach gilt die Wahl des Nutzers")
    }

    /// Die laufende Zeit darf den Chat nicht neu aufbauen: Sie meldet sich nur über die eigene Uhr, höchstens viermal je Sekunde.
    func testClockDoesNotWakeTheChat() {
        let controller = ReadAloudController.shared
        var chat = 0, bar = 0
        let one = controller.objectWillChange.sink { chat += 1 }, two = controller.clock.objectWillChange.sink { bar += 1 }
        defer { one.cancel(); two.cancel() }
        for tick in 0..<100 { controller.clock.update(elapsed: Double(tick) * 0.08, total: 8) }
        XCTAssertEqual(chat, 0)
        XCTAssertLessThanOrEqual(bar, 34)
        XCTAssertGreaterThan(bar, 20)
    }

    func testReadFromSelectionFindsSentence() {
        let segments = ReadAloudPreparer.segments(from: "Osmose ist wichtig. Wasser folgt dem **Gefälle**. Die Zelle schwillt an.", fixedLanguage: .de, fallback: .de, formulaMode: .simple)
        XCTAssertEqual(ReadAloudController.segmentIndex(of: "folgt dem Gefälle", in: segments), 1)
        XCTAssertEqual(ReadAloudController.segmentIndex(of: "Zelle", in: segments), 2)
        XCTAssertEqual(ReadAloudController.segmentIndex(of: "gibt es nicht", in: segments), 0)
    }

    func testModelFormulasFallBackToRules() {
        XCTAssertEqual(FormulaSpeaker.formulas(in: "Es gilt $E = mc^2$ und $x$ sowie $$\\frac{a}{b}$$ und $E = mc^2$."), ["E = mc^2", "\\frac{a}{b}"])
        let plain = FormulaSpeaker.speak("Es gilt $E = mc^2$.", mode: .model, language: .de)
        XCTAssertEqual(plain, FormulaSpeaker.speak("Es gilt $E = mc^2$.", mode: .simple, language: .de))
        FormulaSpeaker.remember("E gleich m c Quadrat", for: "E = mc^2", language: .de)
        XCTAssertEqual(FormulaSpeaker.speak("Es gilt $E = mc^2$.", mode: .model, language: .de), "Es gilt E gleich m c Quadrat.")
    }

    func testChartCommandAndSimilarTopics() {
        XCTAssertNil(ChatViewModel.chartRequest(" ", hasHistory: false))
        XCTAssertEqual(ChatViewModel.chartRequest("", hasHistory: true)?.interactive, false)
        let request = ChatViewModel.chartRequest("interaktiv Enzymkinetik", hasHistory: false)
        XCTAssertEqual(request?.topic, "„Enzymkinetik“")
        XCTAssertEqual(request?.interactive, true)
        XCTAssertTrue(Topic.isSimilar("Biochem", "Biochemie"))
        XCTAssertTrue(Topic.isSimilar("Physiologie", "Physologie"))
        XCTAssertFalse(Topic.isSimilar("Physik", "Physiologie"))
        XCTAssertFalse(Topic.isSimilar("Chemie", "Geochemie"))
    }

    func testCardTextsShowNoRawMarkup() {
        XCTAssertEqual(ReadableText.clean("Bromierung mit $Br_2$ und $FeBr_3$ von **4-Methoxy-3-chloracetophenon**"), "Bromierung mit Br₂ und FeBr₃ von 4-Methoxy-3-chloracetophenon")
        XCTAssertEqual(ReadableText.clean("$\\frac{a}{b} \\cdot x^2$ und `Data: 10`"), "a/b · x² und Data: 10")
        XCTAssertEqual(ReadableText.clean("$V_{max}$ bei \\(\\lambda \\approx 5\\)"), "Vₘₐₓ bei λ ≈ 5")
        XCTAssertEqual(ReadableText.clean("kostet 5 $ und 7 $"), "kostet 5 $ und 7 $")
        XCTAssertEqual(ReadableText.clean("snake_case und 2*3*4"), "snake_case und 2*3*4")
        XCTAssertEqual(ReadableText.clean("λ_min = hc/(e·U_a), d_min, x^2 und {0,1}^n"), "λₘᵢₙ = hc/(e·Uₐ), dₘᵢₙ, x² und {0,1}ⁿ")
        XCTAssertEqual(ReadableText.clean("`d_min` und max_len"), "d_min und max_len")
        XCTAssertEqual(String(ReadableText.rich("Es gilt U_cat hier", size: 15).characters), "Es gilt Ucat hier")
    }

    /// Echte Modelle von diesem Mac, lautlos: sprechen → Datei → jeder Erkenner. Nur mit VERSO_SPEECH_LIVE.
    func testLiveVoicesAndRecognizers() async throws {
        guard let out = ProcessInfo.processInfo.environment["VERSO_SPEECH_LIVE"] else { throw XCTSkip("VERSO_SPEECH_LIVE nicht gesetzt") }
        var report: [String] = [] { didSet { try? report.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8) } }
        let text = "Die Glykolyse baut Glucose in zehn Schritten zu zwei Molekülen Pyruvat ab."
        for (model, language) in [(SpeechModelID.supertonic3, SpeechLanguage?.none), (.phonon40m, .de), (.parakeetUltra, nil), (.nemotron, nil)] where !SpeechModelPaths.isInstalled(model, language: language) {
            let start = Date()
            try await SpeechModelInstaller.install(model, language: language) { _, _ in }
            report.append("übernommen \(model.title): \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
        }
        var samples: [Float] = []
        for id in ["phonon40m/de/Nele", "phonon40m/de/Anton", "supertonic3/de/F1", "supertonic3/de/M5"] {
            let parsed = try XCTUnwrap(SpeechVoice.parse(id))
            let voice = SpeechVoice(engine: parsed.engine, language: parsed.language, name: parsed.name, displayName: parsed.name)
            let start = Date()
            let audio = try await SpeechEngineHost.shared.synthesize(text, voice: voice, speed: 1)
            report.append("\(id): \(String(format: "%.1f", audio.duration)) s Ton in \(String(format: "%.2f", Date().timeIntervalSince(start))) s")
            XCTAssertGreaterThan(audio.duration, 2)
            // auf 16 kHz für die Erkennung
            let ratio = audio.sampleRate / 16_000
            samples = (0..<Int(Double(audio.samples.count) / ratio)).map { audio.samples[min(audio.samples.count - 1, Int(Double($0) * ratio))] }
            await TranscriptionService.shared.configure(model: .parakeetUltra, language: .de, appLanguage: .de)
            let heard = try await TranscriptionService.shared.transcribe(samples: samples)
            report.append("  Ultra hört: \(heard)")
            // Fachwörter schreibt ein Erkenner auch mal anders („Piruva“): Der Satz muss stehen, nicht jeder Buchstabe.
            for word in ["glykolyse", "glucose", "schritten", "molekülen"] { XCTAssertTrue(heard.lowercased().contains(word), heard) }
        }
        await TranscriptionService.shared.configure(model: .nemotron, language: .de, appLanguage: .de)
        report.append("Nemotron am Stück: \(try await TranscriptionService.shared.transcribe(samples: samples))")
        let live = try await TranscriptionService.shared.beginLive()
        XCTAssertTrue(live)
        var partials: [String] = []
        for start in stride(from: 0, to: samples.count, by: 11_200) {
            partials.append(try await TranscriptionService.shared.feedLive(Array(samples[start..<min(samples.count, start + 11_200)])))
        }
        report.append("Nemotron live, Zwischenstände: \(partials.filter { !$0.isEmpty }.prefix(4))")
        report.append("Nemotron live, Ende: \(try await TranscriptionService.shared.endLive())")
        // Diktat ohne Mikrofon: dieselbe Sprache als 48 kHz Stereo durch eine Audio-Engine und den
        // Aufnahme-Baustein, wie sie vom Mikrofon käme.
        let sink = DictationSampleSink()
        try Self.play(samples, through: sink)
        let recorded = sink.take()
        report.append("Diktat: \(recorded.count) von \(samples.count) Samples angekommen")
        for model in [SpeechModelID.parakeetUltra, .nemotron] {
            await TranscriptionService.shared.configure(model: model, language: .de, appLanguage: .de)
            let heard = try await TranscriptionService.shared.transcribe(samples: recorded)
            report.append("Diktat, \(model.title): \(heard)")
            XCTAssertTrue(heard.lowercased().contains("glykolyse") && heard.lowercased().contains("schritten"), heard)
        }
        // Aufnahme als Anhang im Chat: Datei rein, Transkript mit Zeitmarken und Text raus.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("vorlesung-\(UUID().uuidString).wav")
        try SpeechTests.writeWav(SynthesizedAudio(samples: samples, sampleRate: 16_000), to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let vm = ChatViewModel()
        vm.transcriptionEnabled = true
        vm.createNewChat()
        vm.addAudioTranscript(url: file)
        for _ in 0..<200 where vm.activeSession?.messages.last?.documentAttachment?.status == .processing { try await Task.sleep(nanoseconds: 100_000_000) }
        let attachment = try XCTUnwrap(vm.activeSession?.messages.last?.documentAttachment)
        report.append("Audiodatei im Chat: \(attachment.status), \(attachment.extractedText.replacingOccurrences(of: "\n", with: " "))")
        XCTAssertEqual(attachment.status, .completed)
        XCTAssertTrue(attachment.extractedText.contains("[00:00]") && attachment.extractedText.lowercased().contains("glykolyse"), attachment.extractedText)
        await TranscriptionService.shared.unload()
    }

    /// Gibt 16-kHz-Samples als 48-kHz-Stereo-Puffer in den Aufnahme-Baustein, auf einem fremden Thread wie
    /// beim Mikrofon. (Offline-Rendering einer Audio-Engine läuft schneller als Echtzeit und verwirft
    /// dabei Tap-Puffer – das prüfte die Engine, nicht den Baustein.)
    private static func play(_ samples: [Float], through sink: DictationSampleSink, bufferSize: Int = 4_800) throws {
        let wide = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let tap = try XCTUnwrap(DictationRecorder.tap(from: wide, sink: sink, onLevel: { _ in }))
        let long = (0..<samples.count * 3).map { index -> Float in
            let position = Double(index) / 3, left = Int(position), right = min(left + 1, samples.count - 1)
            return samples[left] + (samples[right] - samples[left]) * Float(position - Double(left))
        }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue(label: "mikrofon").async {
            for start in stride(from: 0, to: long.count, by: bufferSize) {
                let part = long[start..<min(long.count, start + bufferSize)]
                guard let buffer = AVAudioPCMBuffer(pcmFormat: wide, frameCapacity: AVAudioFrameCount(part.count)), let channels = buffer.floatChannelData else { continue }
                buffer.frameLength = AVAudioFrameCount(part.count)
                for (offset, value) in part.enumerated() { channels[0][offset] = value; channels[1][offset] = value }
                tap(buffer, AVAudioTime(sampleTime: AVAudioFramePosition(start), atRate: 48_000))
            }
            done.signal()
        }
        done.wait()
    }

    func testDictationTapConvertsToMono16k() throws {
        let tone = (0..<32_000).map { Float(sin(Double($0) * 2 * .pi * 440 / 16_000)) * 0.4 }
        let sink = DictationSampleSink()
        try Self.play(tone, through: sink)
        let heard = sink.take()
        XCTAssertEqual(Double(heard.count), 32_000, accuracy: 400, "Beim Umrechnen geht Ton verloren")
        XCTAssertGreaterThan(heard.map(abs).max() ?? 0, 0.2)
        // Tonhöhe bleibt: 440 Hz sind 880 Nulldurchgänge je Sekunde.
        let middle = Array(heard[8_000..<24_000])
        let crossings = zip(middle, middle.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count
        XCTAssertEqual(Double(crossings), 880, accuracy: 30)
        let silent = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        XCTAssertNotNil(DictationRecorder.tap(from: silent, sink: sink, onLevel: { _ in }))
    }

    /// Ohne diesen Eintrag lehnt macOS das Mikrofon still ab (so ausgeliefert in Build 22 vor der festen Signatur).
    func testMicrophoneEntitlementIsConfigured() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Config/Verso.entitlements"))
        let list = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(list["com.apple.security.device.audio-input"] as? Bool, true)
        let task = try XCTUnwrap(SecTaskCreateFromSelf(nil))
        let value = SecTaskCopyValueForEntitlement(task, "com.apple.security.device.audio-input" as CFString, nil)
        XCTAssertEqual(value as? Bool, true, "Die gebaute App trägt die Berechtigung nicht")
    }
}
