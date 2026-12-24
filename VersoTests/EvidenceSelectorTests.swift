import XCTest
@testable import Verso

/// Vorauswahl der Fundstellen, Suche in zwei Sprachen und Reranker auf diesem Mac.
final class EvidenceSelectorTests: XCTestCase {
    private typealias Candidate = EvidenceSelector.Candidate

    private let german = Candidate(sourceKey: "de", title: "Herzinsuffizienz", text: "Die Therapie erfolgt mit ACE-Hemmern und Betablockern, die nachweislich das Leben verlängern.")
    private let english = Candidate(sourceKey: "en", title: "Heart failure treatment", text: "SGLT2 inhibitors reduce mortality in patients with heart failure and are recommended early.", isEnglish: true)
    private let advert = Candidate(sourceKey: "shop", title: "Herz-Kapseln", text: "Herzinsuffizienz? Unsere Kapseln helfen! Jetzt bestellen, versandkostenfrei ab 25 Euro, mit Gutschein noch günstiger in den Warenkorb.")
    private let sport = Candidate(sourceKey: "sport", title: "Bundesliga", text: "Der Trainer zeigte sich nach dem Sieg gegen den Tabellenführer sehr zufrieden mit seiner Mannschaft.")

    func testKeepsBothLanguagesAndDropsAdsAndSport() {
        let all = [german, english, advert, sport]
        let picked = EvidenceSelector.shortlist(all, query: "Herzinsuffizienz Therapie", english: "heart failure treatment", limit: 30)
        XCTAssertEqual(Set(picked.map(\.index)), [0, 1])
        let onlyGerman = EvidenceSelector.shortlist(all, query: "Herzinsuffizienz Therapie", english: nil, limit: 30)
        XCTAssertEqual(onlyGerman.map(\.index), [0])
    }

    func testAdvertisingIsAllowedWhenAskedFor() {
        XCTAssertTrue(PassageRanker.isAdvertising(advert.text))
        XCTAssertFalse(PassageRanker.isAdvertising("Rabatte senken den Preis und erhöhen oft den Absatz eines Unternehmens."))
        let query = Set(PassageRanker.tokens("Warenkorb Gutschein Versandkosten"))
        XCTAssertFalse(PassageRanker.isAdvertising("Der Warenkorb und der Gutschein im Onlinehandel", ignoring: query))
    }

    func testLongPageDoesNotCrowdOutOthers() {
        let long = (0..<20).map { Candidate(sourceKey: "lang", title: "Citratzyklus", text: "Der Citratzyklus läuft im Mitochondrium ab, Abschnitt \($0) erklärt einen Schritt davon.") }
        let other = Candidate(sourceKey: "kurz", title: "Stoffwechsel", text: "Auch hier wird der Citratzyklus kurz im Zusammenhang mit der Atmungskette erklärt.")
        let picked = EvidenceSelector.shortlist(long + [other], query: "Citratzyklus", english: nil, limit: 6)
        XCTAssertTrue(picked.contains { $0.index == 20 })
    }

    func testRerankerSortsOutAndFallsBack() {
        let all = [german, english, sport]
        let list = [0, 1, 2].map { EvidenceSelector.Ranked(index: $0, score: 1 - Double($0) / 10) }
        XCTAssertEqual(EvidenceSelector.order(list, candidates: all, relevance: [0.4, 0.9, 0.01]).map(\.index), [1, 0])
        XCTAssertEqual(EvidenceSelector.order(list, candidates: all, relevance: [0, 0, 0]).map(\.index), [0, 1, 2], "Nichts passt: Stichwörter")
        XCTAssertEqual(EvidenceSelector.order(list, candidates: all, relevance: nil).map(\.index), [0, 1, 2])
    }

    func testShortenedQueryKeepsContentWords() {
        XCTAssertEqual(PassageRanker.shortened("Wie funktioniert die Fast Fourier Transform und welche Laufzeit hat sie", to: 4), "funktioniert Fast Fourier Transform")
        XCTAssertEqual(PassageRanker.shortened("Citratzyklus", to: 2), "Citratzyklus")
    }

    // MARK: Suche

    private actor Log { var queries: [String] = []; func add(_ q: String) { queries.append(q) } }

    /// Findet nur etwas, wenn die Anfrage höchstens `maxWords` Wörter hat.
    private struct StrictSource: SearchSource {
        let id: ResearchSource
        let maxWords: Int
        let log: Log
        func search(_ query: String, limit: Int) async throws -> [SearchHit] {
            await log.add(query)
            guard query.split(separator: " ").count <= maxWords else { return [] }
            return [SearchHit(source: id, title: "Heart failure", url: "https://\(id.rawValue).org/a", snippet: "",
                              blocks: ["SGLT2 inhibitors reduce mortality in patients with heart failure, as large trials have shown."], rank: 0)]
        }
    }

    private func pipeline(_ source: SearchSource, reranker: Reranker? = nil) -> WebResearchPipeline {
        var settings = ResearchSettings()
        settings.imagesEnabled = false
        var pipeline = WebResearchPipeline(settings: settings, searxngURL: "", reranker: reranker)
        pipeline.sourceOverride = [source]
        return pipeline
    }

    func testSpecialistSourcesGetEnglishAndShorterQueries() async {
        let log = Log()
        let result = await pipeline(StrictSource(id: .pubmed, maxWords: 4, log: log))
            .run("Herzinsuffizienz Therapie Sterblichkeit", english: "heart failure therapy mortality randomized trials")
        let queries = await log.queries
        XCTAssertEqual(queries, ["heart failure therapy mortality randomized trials", "heart failure therapy mortality"])
        XCTAssertEqual(result.passages.count, 1)

        let own = Log()
        _ = await pipeline(StrictSource(id: .wikipedia, maxWords: 9, log: own)).run("Herzinsuffizienz Therapie", english: "heart failure")
        let asked = await own.queries
        XCTAssertEqual(asked, ["Herzinsuffizienz Therapie"], "Wikipedia bekommt die Sprache der Frage")
    }

    private struct BrokenReranker: Reranker {
        func scores(query: String, documents: [String]) async throws -> [Double] { throw URLError(.timedOut) }
    }

    func testFailedRerankerIsVisible() async {
        let result = await pipeline(StrictSource(id: .pubmed, maxWords: 9, log: Log()), reranker: BrokenReranker()).run("heart failure")
        XCTAssertFalse(result.usedReranker)
        XCTAssertFalse(result.passages.isEmpty)
        XCTAssertEqual(result.phases.first { $0.phase == .rerank }?.failed, true)
        XCTAssertTrue(SourceStatusLine.describe(phases: result.phases).contains(L("Reranker nicht verfügbar, nach Stichwörtern sortiert")))
    }

    // MARK: Einstellungen

    func testOlderSettingsKeepTheirServerReranker() throws {
        func decode(_ json: String) throws -> ResearchSettings { try JSONDecoder().decode(ResearchSettings.self, from: Data(json.utf8)) }
        let server = try decode(#"{"rerankerModel":"Qwen3-Reranker","rerankerWindow":60,"sourceDefaultsVersion":2}"#)
        XCTAssertEqual(server.rerankerPlace, .server)
        XCTAssertEqual(server.rerankerWindow, 30, "alter Standardwert")
        let empty = try decode(#"{"rerankerModel":"","rerankerWindow":80,"sourceDefaultsVersion":2}"#)
        XCTAssertEqual(empty.rerankerPlace, .mac)
        XCTAssertEqual(empty.rerankerWindow, 80, "eigener Wert bleibt")
        var chosen = ResearchSettings()
        chosen.localReranker = .qwen3
        XCTAssertEqual(try JSONDecoder().decode(ResearchSettings.self, from: JSONEncoder().encode(chosen)), chosen)
    }

    func testRerankURLOnlyWhereSupported() {
        XCTAssertEqual(ProviderAdapters.adapter(for: .omlx).rerankURL(base: "http://h")?.absoluteString, "http://h/v1/rerank")
        XCTAssertNotNil(ProviderAdapters.adapter(for: .openAICompatible).rerankURL(base: "http://h"))
        XCTAssertNil(ProviderAdapters.adapter(for: .ollama).rerankURL(base: "http://h"))
        XCTAssertNil(ProviderAdapters.adapter(for: .lmStudioNative).rerankURL(base: "http://h"))
        let models = OMLXAdapter().parseModels(["data": [["id": "a", "model_type": "llm"], ["id": "b", "model_type": "reranker"]]])
        XCTAssertEqual(models.filter(\.isReranker).map(\.id), ["b"])
    }

    // MARK: Modelle auf diesem Mac

    func testInstallChecksFileAndCleansUp() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        SpeechModelSources.baseOverride = base
        defer { SpeechModelSources.baseOverride = nil; try? FileManager.default.removeItem(at: base) }
        let model = LocalRerankerID.miniLM
        XCTAssertNil(model.copyOnThisMac)
        // Gleiche Größe, falscher Inhalt: muss an der Prüfsumme scheitern.
        let copy = base.appendingPathComponent("Hippo/Models/rerankers/\(model.download.file)")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: copy.path, contents: nil)
        let handle = try FileHandle(forWritingTo: copy)
        try handle.truncate(atOffset: UInt64(model.download.bytes))
        try handle.close()
        XCTAssertNotNil(model.copyOnThisMac)
        do {
            try await LocalRerankerInstaller.install(model) { _ in }
            XCTFail("Beschädigte Datei angenommen")
        } catch { XCTAssertTrue(error is LocalRerankerInstaller.InstallError, "\(error)") }
        XCTAssertFalse(model.isInstalled)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: LocalRerankerID.root.path).filter { $0.hasSuffix(".partial") }) ?? [], [])
    }

    func testMissingModelFailsCleanly() async {
        do {
            _ = try await LocalReranker(model: .nemotron).scores(query: "a", documents: ["b"])
            XCTFail("Fehler erwartet")
        } catch { XCTAssertTrue(error is LlamaRerankModel.ModelError) }
        let loaded = await LocalRerankerEngine.shared.loadedModel
        XCTAssertNil(loaded)
    }

    /// Mit echten Modellen: `TEST_RUNNER_VERSO_RERANKERS=<Ordner mit den Modelldateien>`.
    func testInstalledModelsJudgeCorrectly() async throws {
        guard let folder = ProcessInfo.processInfo.environment["VERSO_RERANKERS"] else { throw XCTSkip("Nur mit VERSO_RERANKERS") }
        for model in LocalRerankerID.allCases {
            let file = URL(fileURLWithPath: folder).appendingPathComponent(model.download.file)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            let scores = try await Task.detached {
                try LlamaRerankModel(file: file, scoring: model.scoring).scores(query: "Wo findet der Citratzyklus statt?", documents: [
                    "Jetzt 20 % Rabatt auf Vitamin C sichern!", "Der Citratzyklus läuft in der Mitochondrienmatrix ab.",
                    "Paris ist die Hauptstadt Frankreichs.", "The citric acid cycle takes place in the mitochondrial matrix.",
                ], deadline: .distantFuture)
            }.value
            XCTAssertGreaterThan(min(scores[1], scores[3]), 0.5, model.title)
            XCTAssertLessThan(max(scores[0], scores[2]), EvidenceSelector.minimumRelevance, model.title)
        }
    }
}
