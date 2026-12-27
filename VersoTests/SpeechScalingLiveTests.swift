import XCTest
@testable import Verso

/// Misst Vorlesen und Transkription mit echten Modellen, lautlos:
/// `TEST_RUNNER_VERSO_DATA_DIR=<Ordner> TEST_RUNNER_VERSO_SPEECH_SCALING=<Berichtsdatei>`.
@MainActor
final class SpeechScalingLiveTests: XCTestCase {
    private let sentences = [
        "Die Glykolyse baut Glucose in zehn Schritten zu zwei Molekülen Pyruvat ab.", "Dabei entstehen zwei Moleküle Adenosintriphosphat.",
        "Der Citratzyklus läuft in der Matrix der Mitochondrien ab.", "Enzyme senken die Aktivierungsenergie einer Reaktion.",
        "Die Zelle speichert überschüssige Glucose als Glykogen.", "Bei Sauerstoffmangel entsteht aus Pyruvat Laktat.",
        "Das Herz pumpt in Ruhe etwa fünf Liter Blut pro Minute.", "Osmose ist die Bewegung von Wasser durch eine Membran.",
        "Ribosomen übersetzen die Boten-Ribonukleinsäure in Proteine.", "Die Niere filtert täglich große Mengen Flüssigkeit.",
        "Nervenzellen leiten Signale als elektrische Impulse weiter.", "Antikörper erkennen fremde Strukturen und markieren sie.",
    ]

    private func words(_ text: String) -> [String] { text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }

    /// Anteil der Wörter, die in derselben Reihenfolge wiederkehren.
    private func match(_ expected: [String], _ heard: [String]) -> Double {
        var row = [Int](repeating: 0, count: heard.count + 1)
        for word in expected {
            var diagonal = 0
            for index in heard.indices {
                let above = row[index + 1]
                row[index + 1] = word == heard[index] ? diagonal + 1 : max(above, row[index])
                diagonal = above
            }
        }
        return Double(row[heard.count]) / Double(max(1, expected.count))
    }

    func testRealModels() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let out = environment["VERSO_SPEECH_SCALING"], environment["VERSO_DATA_DIR"] != nil else { throw XCTSkip("Nur mit VERSO_SPEECH_SCALING und VERSO_DATA_DIR") }
        var report: [String] = [] { didSet { try? report.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8) } }
        let before = EnergyState.profile
        defer { EnergyState.update(before, omlxWatts: nil) }
        func seconds(_ start: Date) -> Double { Date().timeIntervalSince(start) }
        for model in [SpeechModelID.supertonic3, .parakeetUltra] where !SpeechModelPaths.isInstalled(model) {
            let start = Date()
            try await SpeechModelInstaller.install(model, language: nil) { _, _ in }
            report.append(String(format: "%@ geladen in %.1f s, %d MB", model.title, seconds(start), SpeechModelPaths.directories(for: model, language: nil).reduce(0) { $0 + Int(SpeechModelPaths.size(of: $1) / 1_000_000) }))
        }
        XCTAssertTrue(SpeechModelPaths.hasSupertonicForNeuralEngine(in: SpeechModelPaths.supertonic))

        // Vorlesen: zwölf Sätze nacheinander und mit so vielen zugleich, wie der Modus erlaubt.
        let host = SpeechEngineHost.shared, voice = SpeechVoice(engine: .supertonic3, language: .de, name: "F1", displayName: "Clara")
        var spoken: [SynthesizedAudio] = []
        for tier in ResolvedEnergyTier.allCases {
            EnergyState.update(EffectiveEnergyProfile(tier: tier), omlxWatts: nil)
            let workers = EnergyState.profile.ttsWorkers
            await host.unload(.supertonic3)
            var start = Date()
            _ = try await host.synthesize(sentences[0], voice: voice, speed: 1)
            let cold = seconds(start)
            var last: [SynthesizedAudio] = []
            for run in ["erster", "zweiter"] {
                start = Date()
                last = try await withThrowingTaskGroup(of: (Int, SynthesizedAudio).self) { group in
                    var result = [SynthesizedAudio?](repeating: nil, count: sentences.count), next = 0
                    func add() {
                        guard next < sentences.count else { return }
                        let index = next, text = sentences[index]
                        next += 1
                        group.addTask { (index, try await host.synthesize(text, voice: voice, speed: 1)) }
                    }
                    for _ in 0..<workers { add() }
                    for try await (index, audio) in group { result[index] = audio; add() }
                    return result.compactMap { $0 }
                }
                let took = seconds(start), audio = last.reduce(0) { $0 + $1.duration }
                report.append(String(format: "Supertonic %@, %d zugleich, %@ Lauf: erster Satz kalt %.2f s, %.1f s Ton in %.2f s = %.0fx", "\(tier)", workers, run, cold, audio, took, audio / took))
            }
            spoken = last
        }
        // Weder abgeschnitten noch mit Knacksen: Anfang und Ende sind leise.
        for audio in spoken {
            XCTAssertLessThan(abs(audio.samples.first ?? 1), 0.02)
            XCTAssertLessThan(abs(audio.samples.last ?? 1), 0.02)
        }

        // Transkription: rund zehn Minuten aus den erzeugten Sätzen.
        var samples: [Float] = [], expected: [String] = []
        while samples.count < 600 * 16_000 {
            for (index, audio) in spoken.enumerated() {
                let ratio = audio.sampleRate / 16_000
                samples += (0..<Int(Double(audio.samples.count) / ratio)).map { position -> Float in
                    let place = Double(position) * ratio, left = Int(place), right = min(left + 1, audio.samples.count - 1)
                    return audio.samples[left] + (audio.samples[right] - audio.samples[left]) * Float(place - Double(left))
                }
                samples += [Float](repeating: 0, count: 4_000)
                expected += words(sentences[index])
            }
        }
        let service = TranscriptionService.shared
        await service.configure(model: .parakeetUltra, language: .de, appLanguage: .de)
        _ = try await service.transcribe(samples: Array(samples.prefix(16_000 * 8)))
        var quiet = EnergySettings()
        quiet.saverPowerBudget = .quiet
        for (name, profile) in ResolvedEnergyTier.allCases.map({ ("\($0)", EffectiveEnergyProfile(tier: $0)) }) + [("saver leise", EffectiveEnergyProfile(tier: .saver, settings: quiet))] {
            EnergyState.update(profile, omlxWatts: nil)
            let start = Date()
            let sections = try await service.transcribeSections(samples: samples)
            let took = seconds(start), text = sections.map(\.text).joined(separator: " "), quality = match(expected, words(text))
            report.append(String(format: "Parakeet Ultra %@, %d zugleich: %.0f s Ton in %.2f s = %.0fx, %d Abschnitte, %.1f %% der Wörter in Reihenfolge", name,
                                 TranscriptionService.parallelSections(sampleCount: samples.count, energy: profile), Double(samples.count) / 16_000, took,
                                 Double(samples.count) / 16_000 / took, sections.count, quality * 100))
            XCTAssertGreaterThan(quality, 0.85, name)
            XCTAssertEqual(sections.map(\.start), sections.map(\.start).sorted(), "Zeitmarken steigen")
            XCTAssertGreaterThan(sections.last?.start ?? 0, 480)
        }
        await service.unload()
        host.unloadAll()
    }
}
