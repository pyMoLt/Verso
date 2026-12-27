import XCTest
@testable import Verso

/// Was Verso dem Server mitschickt: ohne Einstellung nichts, mit „Nur Server-Standard“ gar nichts Eigenes.
@MainActor
final class ServerDefaultsTests: XCTestCase {
    private let messages: [[String: Any]] = [["role": "user", "content": "x"]]
    private let required: Set<String> = ["model", "messages", "stream", "stream_options"]
    private let purposes: [ChatRequestBuilder.Purpose] = [
        .chat, .step, .inline(thinking: .serverDefault), .background(useBackgroundModel: true, disableThinking: false),
    ]

    override func setUp() async throws { ModelSettingsRegistry.shared.update([:]) }
    override func tearDown() async throws {
        ModelSettingsRegistry.shared.update([:])
        URLProtocol.unregisterClass(ScriptedServer.self)
    }

    private func profile(_ provider: EndpointProvider = .omlx, host: String = "scripted.test", model: String = "m") -> EndpointProfile {
        EndpointProfile(name: host, baseURL: "http://\(host)", model: model, provider: provider)
    }

    private func everySetting() -> ModelSettings {
        var s = ModelSettings()
        s.thinking = .on; s.thinkingBudget = 500; s.reasoningEffort = "high"; s.temperature = 0.3; s.topP = 0.8; s.topK = 9; s.minP = 0.1
        s.presencePenalty = 0.2; s.repetitionPenalty = 1.1; s.maxTokens = 700; s.contextWindow = 9_000
        s.templateKwargs = ["flag": "true"]
        s.extraParameters = ["typical_p": "0.9", "chat": #"{"a":[1,2]}"#, "messages": "nein"]
        return s
    }

    func testNothingSetSendsOnlyRequiredFields() {
        for provider in [EndpointProvider.omlx, .openAICompatible, .lmStudioNative, .mlx] {
            for purpose in purposes {
                let payload = ChatRequestBuilder(profile: profile(provider)).payload(messages: messages, purpose: purpose, stream: true)
                XCTAssertTrue(Set(payload.keys).isSubset(of: required), "\(provider) \(purpose): \(payload.keys.sorted())")
            }
        }
        // Ollama kürzt ohne Fenster still; das ist die einzige Vorgabe.
        let ollama = ChatRequestBuilder(profile: profile(.ollama)).payload(messages: messages, purpose: .chat, stream: true)
        XCTAssertEqual((ollama["options"] as? [String: Any])?.keys.sorted(), ["num_ctx"])
    }

    func testModelSettingsReachEveryPurpose() {
        let p = profile()
        ModelSettingsRegistry.shared.update([ModelSettings.key(for: p.model): everySetting()])
        for purpose in purposes {
            let payload = ChatRequestBuilder(profile: p).payload(messages: messages, purpose: purpose, stream: true)
            XCTAssertEqual(payload["temperature"] as? Double, 0.3, "\(purpose)")
            XCTAssertEqual(payload["top_k"] as? Int, 9, "\(purpose)")
            XCTAssertEqual(payload["reasoning_effort"] as? String, "high", "\(purpose)")
            XCTAssertEqual(payload["typical_p"] as? Double, 0.9, "\(purpose)")
            XCTAssertEqual((payload["chat"] as? [String: Any])?["a"] as? [Int], [1, 2])
            XCTAssertEqual((payload["messages"] as? [[String: Any]])?.count, 1, "Pflichtfelder bleiben")
            let kwargs = payload["chat_template_kwargs"] as? [String: Any]
            XCTAssertEqual(kwargs?["enable_thinking"] as? Bool, true)
            XCTAssertEqual(kwargs?["flag"] as? Bool, true)
        }
    }

    func testServerDefaultsOnlySendsNoOwnValues() throws {
        for provider in EndpointProvider.allCases {
            var p = profile(provider)
            p.params = ModelParams(temperature: 0.1, topP: 0.2, topK: 3, maxTokens: 50, seed: 1, stop: ["x"])
            p.contextSizeOverride = 4_096
            p.serverDefaultsOnly = true
            ModelSettingsRegistry.shared.update([ModelSettings.key(for: p.model): everySetting()])
            for purpose in purposes + [.inline(thinking: .off), .background(useBackgroundModel: true, disableThinking: true)] {
                let payload = ChatRequestBuilder(profile: p).payload(messages: messages, purpose: purpose, stream: true, maxTokens: 900, defaultThinking: .off)
                XCTAssertTrue(Set(payload.keys).isSubset(of: required), "\(provider) \(purpose): \(payload.keys.sorted())")
            }
            // Werkzeuge und Antwortformat gehören zur Aufgabe, nicht zum Modell.
            let chat = ChatRequestBuilder(profile: p).payload(messages: messages, purpose: .chat, stream: true, tools: [["type": "function"]], jsonSchema: ("a", [:]))
            XCTAssertNotNil(chat["tools"])
            XCTAssertNotNil(chat[provider == .ollama ? "format" : "response_format"])
            let copy = try JSONDecoder().decode(EndpointProfile.self, from: JSONEncoder().encode(p))
            XCTAssertTrue(copy.serverDefaultsOnly)
            XCTAssertEqual(copy.params, p.params, "Werte bleiben gespeichert")
        }
    }

    func testExplainThinkingFollowsSetting() {
        let builder = ChatRequestBuilder(profile: profile())
        func thinking(_ mode: ThinkingMode) -> Bool? {
            (builder.payload(messages: messages, purpose: .inline(thinking: mode), stream: true)["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool
        }
        XCTAssertEqual(thinking(.off), false)
        XCTAssertEqual(thinking(.on), true)
        XCTAssertNil(thinking(.serverDefault))
        XCTAssertEqual(PersistedSettings.defaults.explainThinking, .off)
    }

    // MARK: Abgelehnte Parameter

    private func scripted() -> URLSession {
        ScriptedServer.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScriptedServer.self]
        return URLSession(configuration: config)
    }

    func testRejectedParametersAreDroppedOnce() async throws {
        let session = scripted()
        ScriptedServer.unknownFields = ["top_k"]
        ScriptedServer.replies = [.text("eins"), .text("zwei")]
        var p = profile()
        p.params.topK = 5
        let builder = ChatRequestBuilder(profile: p)
        let noticed = expectation(forNotification: .serverRejectedParameters, object: nil) { ($0.userInfo?["names"] as? [String])?.contains("top_k") == true }
        noticed.assertForOverFulfill = false
        let text = try await LLMClient.complete(builder.urlRequest(payload: builder.payload(messages: messages, purpose: .chat, stream: false), stream: false), session: session)
        XCTAssertEqual(text, "eins")
        var streamed = ""
        for try await event in LLMClient.stream(try builder.urlRequest(payload: builder.payload(messages: messages, purpose: .chat, stream: true), stream: true), format: .sse, session: session) {
            if case .content(let chunk) = event { streamed += chunk }
        }
        XCTAssertEqual(streamed, "zwei")
        await fulfillment(of: [noticed], timeout: 5)
        XCTAssertTrue(ScriptedServer.bodies.allSatisfy { $0["top_k"] == nil && $0["messages"] != nil })
    }

    func testRejectionWithoutExtrasKeepsFirstError() async {
        let session = scripted()
        ScriptedServer.unknownFields = ["messages"]
        var p = profile()
        p.params.topK = 5
        let builder = ChatRequestBuilder(profile: p)
        do {
            _ = try await LLMClient.complete(builder.urlRequest(payload: builder.payload(messages: messages, purpose: .chat, stream: false), stream: false), session: session)
            XCTFail("Fehler erwartet")
        } catch let EndpointManager.EndpointError.httpError(code, message) {
            XCTAssertEqual(code, 422)
            XCTAssertEqual(message, "Extra inputs are not permitted")
        } catch { XCTFail("\(error)") }
    }

    // MARK: Server je Aufgabe

    func testBackgroundServerWithFallbackToMainModel() async throws {
        URLProtocol.registerClass(ScriptedServer.self)
        ScriptedServer.reset()
        let vm = ChatViewModel()
        let main = profile(host: "haupt.scripted.test", model: "gross")
        var helper = profile(host: "neben.scripted.test", model: "mittel")
        vm.profiles = [main, helper]
        vm.activeProfileID = main.id

        ScriptedServer.replies = [.text("a")]
        _ = await vm.sendInvisiblePrompt("x", context: [], useBackgroundJobModel: true)
        XCTAssertEqual(ScriptedServer.asked, ["haupt.scripted.test/gross"], "Standard: derselbe Server wie das Hauptmodell")

        vm.backgroundProfileID = helper.id
        vm.backgroundModelSource = .otherEndpoint
        helper.backgroundJobModel = "klein"
        vm.profiles = [main, helper]
        ScriptedServer.replies = [.text("b"), .text("c")]
        let title = await vm.sendInvisiblePrompt("x", context: [], useBackgroundJobModel: true)
        XCTAssertEqual(title, "b")
        XCTAssertEqual(ScriptedServer.asked.last, "neben.scripted.test/klein")
        _ = await vm.sendInvisiblePrompt("x", context: [])
        XCTAssertEqual(ScriptedServer.asked.last, "haupt.scripted.test/gross", "Quiz und Karten bleiben beim Hauptmodell")

        ScriptedServer.offline = ["neben.scripted.test"]
        ScriptedServer.replies = [.text("d")]
        let rescued = await vm.sendInvisiblePrompt("x", context: [], useBackgroundJobModel: true)
        XCTAssertEqual(rescued, "d")
        XCTAssertEqual(ScriptedServer.asked.last, "haupt.scripted.test/gross")
        XCTAssertNil(vm.lastInvisiblePromptError)

        vm.deleteProfile(id: helper.id)
        XCTAssertNil(vm.backgroundProfileID)
        XCTAssertEqual(vm.backgroundModelSource, .sameEndpoint)
    }

    func testRerankerFollowsChoice() {
        let vm = ChatViewModel()
        let main = profile(host: "haupt.scripted.test"), other = profile(.openAICompatible, host: "neben.scripted.test")
        vm.profiles = [main, other]
        vm.activeProfileID = main.id
        vm.research = ResearchSettings()
        XCTAssertNil(vm.selectedReranker, "Ohne Modell sortiert die Vorauswahl")
        vm.research.rerankerPlace = .server
        vm.research.rerankerModel = "r"
        XCTAssertEqual((vm.selectedReranker as? ServerReranker)?.profile.id, main.id)
        vm.research.rerankerProfileID = other.id
        XCTAssertEqual((vm.selectedReranker as? ServerReranker)?.profile.id, other.id)
        vm.research.rerankerMode = .off
        XCTAssertNil(vm.selectedReranker)
    }
}
