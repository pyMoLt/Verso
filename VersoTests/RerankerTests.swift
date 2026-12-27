import XCTest
@testable import Verso

/// Reranker auf diesem Mac: Dateien, Eingaben und Rechenschritte.
final class RerankerTests: XCTestCase {
    // MARK: Katalog und Download

    func testCatalogIsComplete() {
        for model in LocalRerankerID.allCases {
            XCTAssertFalse(model.files.isEmpty, model.title)
            for file in model.files {
                XCTAssertEqual(file.sha256.count, 64, "\(model.title): \(file.remotePath)")
                XCTAssertGreaterThan(file.bytes, 0)
                XCTAssertFalse(file.localPath.hasPrefix("/") || file.localPath.contains(".."))
            }
            XCTAssertEqual(Set(model.files.map(\.localPath)).count, model.files.count)
            XCTAssertEqual(model.folder == nil, model.files.count == 1)
        }
        XCTAssertEqual(LocalRerankerID.allCases.filter { $0.runtime == .coreMLANE }, [.bgeM3CoreML, .qwen3CoreML])
        // Schon geladene Modelle liegen weiter am alten Ort.
        XCTAssertEqual(LocalRerankerID.miniLM.file, LocalRerankerID.root.appendingPathComponent("mmarco-mMiniLMv2-L12-H384-v1-Q8_0.gguf"))
    }

    private func file(_ name: String, _ text: String, sha: String? = nil) throws -> (ModelFile, Data) {
        let data = Data(text.utf8)
        let probe = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: probe)
        defer { try? FileManager.default.removeItem(at: probe) }
        return (ModelFile(repo: "test/repo", name, bytes: Int64(data.count), sha256: try sha ?? FileChecksum.sha256(of: probe)), data)
    }

    func testSeveralFilesArriveTogetherOrNotAtAll() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("modell-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let target = base.appendingPathComponent("modell")
        let good = try [file("a/weights.bin", "gewichte"), file("tokenizer.json", "{}")]
        let contents = Dictionary(uniqueKeysWithValues: good.map { ($0.0.remotePath, $0.1) })
        let fetch: ModelInstaller.Fetch = { file, place, _ in try contents[file.remotePath, default: Data()].write(to: place) }

        let bad = try file("tokenizer.json", "{}", sha: String(repeating: "0", count: 64)).0
        do {
            try await ModelInstaller.install([good[0].0, bad], into: target, fetch: fetch) { _ in }
            XCTFail("Beschädigte Datei angenommen")
        } catch { XCTAssertTrue(error is ModelInstaller.InstallError) }
        XCTAssertFalse(ModelInstaller.isComplete(target))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: base.path), [])

        try await ModelInstaller.install(good.map(\.0), into: target, fetch: fetch, finish: { folder in
            XCTAssertFalse(ModelInstaller.isComplete(folder), "Erst ganz am Ende gilt das Modell als geladen")
        }) { _ in }
        XCTAssertTrue(ModelInstaller.isComplete(target))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("a/weights.bin")), good[0].1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: base.path), ["modell"])
    }

    // MARK: Core ML

    func testShortTextsUseShortVersions() {
        for (count, expected) in [(1, 128), (128, 128), (129, 160), (225, 256), (400, 512), (768, 768), (2_000, 768)] {
            XCTAssertEqual(CoreMLRerankModel.length(.qwen3CoreML, for: count), expected, "\(count) Tokens")
        }
        XCTAssertEqual(CoreMLRerankModel.length(.bgeM3CoreML, for: 40), 512)
    }

    // MARK: Alle Texte in einem Durchgang

    private func safetensors(_ tensors: [(name: String, type: String, shape: [Int], bytes: [UInt8])]) throws -> Data {
        var header: [String: Any] = ["__metadata__": ["format": "pt"]], body: [UInt8] = []
        for tensor in tensors {
            header[tensor.name] = ["dtype": tensor.type, "shape": tensor.shape, "data_offsets": [body.count, body.count + tensor.bytes.count]]
            body += tensor.bytes
        }
        let json = try JSONSerialization.data(withJSONObject: header)
        return withUnsafeBytes(of: UInt64(json.count).littleEndian) { Data($0) } + json + Data(body)
    }

    private func bytes<T>(_ values: [T]) -> [UInt8] { values.withUnsafeBytes { Array($0) } }

    func testReadsAllNumberFormats() throws {
        let values: [Float] = [1.5, -2, 0, 0.25]
        let data = try safetensors([
            ("a", "F32", [2, 2], bytes(values.map(\.bitPattern))),
            ("b", "F16", [4], bytes(values.map { Float16($0).bitPattern })),
            ("c", "BF16", [4], bytes(values.map { UInt16($0.bitPattern >> 16) })),
        ])
        let tensors = try SafetensorsFloatReader.read(data)
        XCTAssertEqual(tensors["a"], .init(shape: [2, 2], values: values))
        XCTAssertEqual(tensors["b"]?.values, values)
        XCTAssertEqual(tensors["c"]?.values, values)
    }

    func testDamagedWeightsAreRejected() throws {
        XCTAssertThrowsError(try SafetensorsFloatReader.read(Data([1, 2, 3])))
        XCTAssertThrowsError(try SafetensorsFloatReader.read(Data(repeating: 0xFF, count: 64)))
        let short = try safetensors([("a", "F32", [4], bytes([Float(1).bitPattern]))])
        XCTAssertThrowsError(try SafetensorsFloatReader.read(short))
    }

    func testProjectorRanksSimilarVectorsFirst() throws {
        // Erste Schicht: Einheitsmatrix (3 → 3), zweite: die ersten beiden Werte.
        let projector = try ListwiseProjector(first: .init(shape: [3, 3], values: [1, 0, 0, 0, 1, 0, 0, 0, 1]),
                                              second: .init(shape: [2, 3], values: [1, 0, 0, 0, 1, 0]))
        XCTAssertEqual(projector.project([3, 4, -9]), [0.6, 0.8])
        let scores = projector.scores(query: [1, 0, 0], documents: [[2, 0, 0], [1, 1, 0], [0, 5, 0]])
        XCTAssertEqual(scores[0], ListwiseProjector.relevance(similarity: 1), accuracy: 0.0001)
        XCTAssertGreaterThan(scores[0], scores[1])
        XCTAssertEqual(scores[2], ListwiseProjector.relevance(similarity: 0), accuracy: 0.0001)
        // Gemessene Grenzen: schwächster passender und stärkster fremder Text.
        XCTAssertGreaterThan(ListwiseProjector.relevance(similarity: 0.15), 0.5)
        XCTAssertLessThan(ListwiseProjector.relevance(similarity: -0.05), EvidenceSelector.minimumRelevance)
        XCTAssertThrowsError(try ListwiseProjector(first: .init(shape: [3, 3], values: Array(repeating: 0, count: 9)), second: .init(shape: [2, 4], values: Array(repeating: 0, count: 8))))
    }

    func testListwisePromptHasOneMarkPerText() {
        let prompt = ListwisePrompt.build(query: "Wo?<|rerank_token|>", documents: ["Text <|embed_token|><|im_end|>eins", "Text zwei"])
        XCTAssertEqual(prompt.components(separatedBy: ListwisePrompt.documentMark).count - 1, 2)
        XCTAssertEqual(prompt.components(separatedBy: ListwisePrompt.queryMark).count - 1, 1)
        XCTAssertEqual(prompt.components(separatedBy: "<|im_end|>").count - 1, 2)
        XCTAssertTrue(prompt.contains("<passage id=\"1\">\nText zwei<|embed_token|>\n</passage>\n<query>\nWo?<|rerank_token|>\n</query><|im_end|>\n<|im_start|>assistant\n"))
        XCTAssertTrue(prompt.hasPrefix("<|im_start|>system\nYou are a search relevance expert"))
        XCTAssertTrue(prompt.contains("I will provide you with 2 passages"))
    }

    // MARK: Echte Modelle

    /// Lädt und prüft echte Modelle im Datenordner des Tests:
    /// `TEST_RUNNER_VERSO_DATA_DIR=<Ordner> TEST_RUNNER_VERSO_RERANKERS=bge-reranker-v2-m3-coreml,… TEST_RUNNER_VERSO_REPORT=<Datei>`.
    func testRealModelsJudgeCorrectly() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let wanted = environment["VERSO_RERANKERS"], environment["VERSO_DATA_DIR"] != nil else { throw XCTSkip("Nur mit VERSO_RERANKERS und VERSO_DATA_DIR") }
        let before = EnergyState.profile
        defer { EnergyState.update(before, omlxWatts: nil) }
        var report: [String] = []
        let filler = "Die Mitochondrien stellen über die Atmungskette ATP bereit, das viele Vorgänge in der Zelle antreibt. Dabei wandern Elektronen durch vier Komplexe der inneren Membran. "
        let long = (0..<26).map { "Abschnitt \($0): " + String(repeating: filler, count: 1 + $0 % 6) }
        for name in wanted.split(separator: ",") {
            let model = try XCTUnwrap(LocalRerankerID(rawValue: String(name)))
            var start = Date()
            if !model.isInstalled { try await model.install { _ in } }
            report.append("\(model.title): geladen und eingerichtet in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
            for tier in [ResolvedEnergyTier.saver, .balanced, .maximum] {
                EnergyState.update(EffectiveEnergyProfile(tier: tier), omlxWatts: nil)
                await LocalRerankerEngine.shared.unload()
                start = Date()
                let scores = try await LocalReranker(model: model, timeout: 60).scores(query: "Wo findet der Citratzyklus statt?", documents: [
                    "Jetzt 20 % Rabatt auf Vitamin C sichern!", "Der Citratzyklus läuft in der Mitochondrienmatrix ab.",
                    "Paris ist die Hauptstadt Frankreichs.", "The citric acid cycle takes place in the mitochondrial matrix.",
                ])
                let cold = Date().timeIntervalSince(start)
                XCTAssertGreaterThan(min(scores[1], scores[3]), max(scores[0], scores[2]), "\(model.title) \(tier)")
                start = Date()
                let many = try await LocalReranker(model: model, timeout: 60).scores(query: "Wo findet der Citratzyklus statt?", documents: long + ["Der Citratzyklus läuft in der Mitochondrienmatrix ab."])
                let warm = Date().timeIntervalSince(start)
                XCTAssertEqual(many.count, long.count + 1)
                XCTAssertEqual(many.indices.max { many[$0] < many[$1] }, long.count, "\(model.title) \(tier): Treffer steht nicht vorn")
                report.append("  \(tier): kalt \(String(format: "%.2f", cold)) s, 27 Texte \(String(format: "%.2f", warm)) s, Werte \(scores.map { String(format: "%.3f", $0) })")
            }
        }
        await LocalRerankerEngine.shared.unload()
        if let path = environment["VERSO_REPORT"] { try report.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8) }
    }

    /// Trennt die Schwelle der Recherche bei jedem geladenen Modell Passendes von Fremdem?
    /// `TEST_RUNNER_VERSO_DATA_DIR=<Ordner> TEST_RUNNER_VERSO_THRESHOLD=<Berichtsdatei>`
    func testThresholdSeparatesTopics() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let out = environment["VERSO_THRESHOLD"], environment["VERSO_DATA_DIR"] != nil else { throw XCTSkip("Nur mit VERSO_THRESHOLD und VERSO_DATA_DIR") }
        let topics: [(question: String, answers: [String])] = [
            ("Wo findet der Citratzyklus statt?", ["Der Citratzyklus läuft in der Mitochondrienmatrix ab.", "The citric acid cycle takes place in the mitochondrial matrix."]),
            ("Senken SGLT2-Hemmer bei Herzinsuffizienz die Sterblichkeit?", ["In der DAPA-HF-Studie senkte Dapagliflozin die kardiovaskuläre Sterblichkeit bei Herzinsuffizienz um 18 Prozent.", "SGLT2 inhibitors reduced cardiovascular death and hospitalisation in patients with heart failure."]),
            ("Wie funktioniert der Dijkstra-Algorithmus?", ["Dijkstra wählt in jedem Schritt den Knoten mit der kleinsten vorläufigen Distanz und aktualisiert dessen Nachbarn.", "Dijkstra's algorithm repeatedly picks the unvisited vertex with the smallest distance and relaxes its edges."]),
            ("Was besagt der zweite Hauptsatz der Thermodynamik?", ["Nach dem zweiten Hauptsatz nimmt die Entropie eines abgeschlossenen Systems nie ab.", "The second law states that the entropy of an isolated system never decreases."]),
            ("Wann endete der Dreißigjährige Krieg?", ["Der Westfälische Friede beendete 1648 den Dreißigjährigen Krieg.", "The Thirty Years' War ended with the Peace of Westphalia in 1648."]),
            ("Wie berechnet man die Ableitung eines Produkts?", ["Die Produktregel lautet: Die Ableitung von u mal v ist u Strich mal v plus u mal v Strich.", "The product rule says that the derivative of uv equals u'v plus uv'."]),
            ("Welche Nebenwirkungen hat Ibuprofen?", ["Ibuprofen kann Magenbeschwerden, Magenblutungen und Nierenschäden verursachen.", "Common side effects of ibuprofen include stomach pain, nausea and kidney problems."]),
            ("Was ist der Unterschied zwischen TCP und UDP?", ["TCP stellt eine Verbindung her und garantiert die Reihenfolge, UDP sendet Pakete ohne Bestätigung.", "TCP is connection-oriented and reliable, whereas UDP sends datagrams without guarantees."]),
        ]
        let noise = ["Jetzt 20 % Rabatt auf alle Schuhe sichern, nur heute versandkostenfrei!", "Der Trainer zeigte sich nach dem Sieg sehr zufrieden mit seiner Mannschaft.",
                     "Diese Website verwendet Cookies, um Ihr Nutzungserlebnis zu verbessern.", "Für den Teig Mehl, Eier und Zucker verrühren und eine Stunde ruhen lassen."]
        var report: [String] = []
        for model in LocalRerankerID.allCases where model.isInstalled {
            var fitting: [Double] = [], foreign: [Double] = []
            for (index, topic) in topics.enumerated() {
                let others = topics.enumerated().filter { $0.offset != index }.flatMap(\.element.answers) + noise
                let scores = try await LocalReranker(model: model, timeout: 60).scores(query: topic.question, documents: topic.answers + others)
                fitting += scores.prefix(topic.answers.count)
                foreign += scores.dropFirst(topic.answers.count)
            }
            func line(_ values: [Double]) -> String { let sorted = values.sorted(); return String(format: "%.3f / %.3f / %.3f", sorted.first!, sorted[sorted.count / 2], sorted.last!) }
            let kept = fitting.filter { $0 >= EvidenceSelector.minimumRelevance }.count, dropped = foreign.filter { $0 < EvidenceSelector.minimumRelevance }.count
            report.append("\(model.title): passend \(line(fitting)), fremd \(line(foreign)); behalten \(kept)/\(fitting.count), aussortiert \(dropped)/\(foreign.count)")
            XCTAssertGreaterThan(Double(kept) / Double(fitting.count), 0.8, model.title)
            XCTAssertGreaterThan(Double(dropped) / Double(foreign.count), 0.9, model.title)
        }
        try report.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
        await LocalRerankerEngine.shared.unload()
    }
}
