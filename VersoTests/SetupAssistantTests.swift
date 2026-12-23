import XCTest
import SwiftUI
@testable import Verso

/// Einrichtung: schreibt alle Einstellungen, Vorbelegung nach der Übernahme, erscheint einmal.
@MainActor
final class SetupAssistantTests: XCTestCase {
    private var folder: URL!
    private var toolStates: [String: Bool] = [:]

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("setup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        toolStates = Dictionary(uniqueKeysWithValues: ToolRegistry.shared.tools.map { ($0.name, $0.isEnabled) })
    }

    override func tearDown() async throws {
        for (name, on) in toolStates { ToolRegistry.shared.tool(named: name)?.isEnabled = on }
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeViewModel(existing: Bool) -> ChatViewModel {
        let vm = ChatViewModel()
        vm.sessions = []; vm.archivedSessions = []; vm.cards = []; vm.topics = []
        vm.modelSettings = [:]
        vm.setupVersion = 0
        vm.setupCompleted = existing
        vm.searxngServers = []
        vm.activeSearXNGServerID = nil
        vm.readAloudEnabled = false
        vm.transcriptionEnabled = false
        vm.mcpEnabled = false
        if existing {
            let profile = EndpointProfile(name: "Mein Server", baseURL: "https://studio.local:9000/api", apiKey: "geheim", model: "qwen3",
                                          isRemote: true, contextSizeOverride: 65_536, provider: .ollama)
            vm.profiles = [profile]
            vm.activeProfileID = profile.id
            vm.searxngURL = "http://studio.local:8888"
            vm.research.apiContactEmail = "ich@example.org"
        }
        return vm
    }

    private func go(_ setup: SetupAssistantModel, to step: SetupStep) {
        while setup.step != step, setup.step != .done { setup.skip() }
        XCTAssertEqual(setup.step, step)
    }

    // MARK: Erscheinen

    func testShowsOnceForUpgradersAndNewInstalls() throws {
        let upgraded = try JSONDecoder().decode(PersistedSettings.self, from: Data(#"{"setupCompleted": true}"#.utf8))
        XCTAssertTrue(upgraded.setupCompleted)
        XCTAssertEqual(upgraded.setupVersion, 0, "Einstellungen aus 4.x kennen die Fassung nicht → Einrichtung erscheint")

        let vm = makeViewModel(existing: true)
        XCTAssertTrue(vm.needsSetup)
        SetupAssistantModel(viewModel: vm, dataFolder: folder).finish()
        XCTAssertFalse(vm.needsSetup)
        XCTAssertTrue(vm.setupCompleted)

        var saved = upgraded
        saved.setupVersion = SetupAssistantModel.currentVersion
        let again = try JSONDecoder().decode(PersistedSettings.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(again.setupVersion, 5)
    }

    func testOriginRecognizesMigration() throws {
        let vm = makeViewModel(existing: true)
        vm.sessions = [ChatSession(title: "a", messages: [ChatMessage(role: "user", content: "x")]), ChatSession(title: "leer")]
        vm.archivedSessions = [ChatSession(title: "b")]
        vm.cards = [Flashcard(front: "f", back: "b")]
        vm.topics = [Topic(name: "Bio", color: .violet)]
        XCTAssertEqual(SetupAssistantModel(viewModel: vm, dataFolder: folder).origin, .existing(chats: 2, cards: 1, topics: 1))
        try Data("{}".utf8).write(to: folder.appendingPathComponent(LegacyMigration.markerFileName))
        XCTAssertEqual(SetupAssistantModel(viewModel: vm, dataFolder: folder).origin, .migrated(chats: 2, cards: 1, topics: 1))
        try FileManager.default.removeItem(at: folder.appendingPathComponent(LegacyMigration.markerFileName))
        XCTAssertEqual(SetupAssistantModel(viewModel: makeViewModel(existing: false), dataFolder: folder).origin, .new)
    }

    // MARK: Schritte

    func testConditionalSteps() {
        let setup = SetupAssistantModel(viewModel: makeViewModel(existing: false), dataFolder: folder)
        setup.features = []
        XCTAssertEqual(setup.steps, [.welcome, .appearance, .models, .features, .permissions, .done])
        setup.features = [.research, .python, .transcription]
        XCTAssertEqual(setup.steps, SetupStep.allCases)
        setup.features = [.readAloud]
        XCTAssertTrue(setup.steps.contains(.voices))
        XCTAssertFalse(setup.steps.contains(.research))
    }

    func testPrefillFromExistingSettings() {
        let vm = makeViewModel(existing: true)
        vm.modelSettings[ModelSettings.key(for: "qwen3")] = { var s = ModelSettings(); s.vision = false; return s }()
        let setup = SetupAssistantModel(viewModel: vm, dataFolder: folder)
        XCTAssertEqual(setup.place, .remote)
        XCTAssertEqual(setup.server, .ollama)
        XCTAssertEqual(setup.host, "studio.local")
        XCTAssertEqual(setup.port, "9000")
        XCTAssertEqual(setup.apiKey, "geheim")
        XCTAssertEqual(setup.model, "qwen3")
        XCTAssertFalse(setup.sendsImages)
        XCTAssertEqual(setup.serverURL, "https://studio.local:9000/api", "Protokoll und Pfad bleiben")
        XCTAssertEqual(setup.searxngURL, "http://studio.local:8888")
        XCTAssertEqual(setup.contactEmail, "ich@example.org")
        XCTAssertEqual(setup.features, Set(Feature.allCases.filter { FeatureSwitches.isOn($0, vm) }))
    }

    func testConfirmWritesEverySetting() {
        let vm = makeViewModel(existing: false)
        vm.profiles = []
        let setup = SetupAssistantModel(viewModel: vm, dataFolder: folder)
        go(setup, to: .models)
        setup.choose(SetupPlace.remote)
        XCTAssertFalse(setup.canConfirm, "Ohne Rechnername geht es nicht weiter")
        setup.choose(SetupServer.lmStudio)
        setup.host = " studio "
        XCTAssertEqual(setup.port, "1234")
        setup.apiKey = "k"
        setup.model = "gemma"
        setup.sendsImages = false
        XCTAssertTrue(setup.canConfirm)
        setup.confirm()
        XCTAssertEqual(vm.activeProfile?.baseURL, "http://studio:1234")
        XCTAssertEqual(vm.activeProfile?.provider, .lmStudioNative)
        XCTAssertEqual(vm.activeProfile?.model, "gemma")
        XCTAssertEqual(vm.activeProfile?.apiKey, "k")
        XCTAssertEqual(vm.activeProfile?.isRemote, true)
        XCTAssertEqual(vm.modelSettings[ModelSettings.key(for: "gemma")]?.vision, false)

        XCTAssertEqual(setup.step, .features)
        setup.features = [.research, .readAloud]
        setup.confirm()
        XCTAssertTrue(vm.searchEnabled)
        XCTAssertTrue(vm.readAloudEnabled)
        XCTAssertFalse(vm.transcriptionEnabled)
        XCTAssertFalse(FeatureSwitches.isOn(.python, vm))

        XCTAssertEqual(setup.step, .research)
        XCTAssertEqual(setup.searxngHost, "studio", "Neu: SearXNG läuft meist auf demselben Rechner")
        setup.sources = [.searxng, .wikipedia]
        setup.contactEmail = " ich@example.org "
        setup.confirm()
        XCTAssertEqual(vm.searxngURL, "http://studio:8082")
        XCTAssertEqual(vm.research.enabledSources, [.searxng, .wikipedia])
        XCTAssertEqual(vm.research.apiContactEmail, "ich@example.org")
        XCTAssertEqual(setup.step, .voices, "Python ist aus")
        setup.confirm(); setup.confirm()
        XCTAssertEqual(setup.step, .done)
        XCTAssertTrue(vm.needsSetup, "Erst „Los geht's“ schließt ab")
    }

    func testEditingKeepsTheRestOfTheProfile() {
        let vm = makeViewModel(existing: true)
        let id = vm.profiles[0].id
        let setup = SetupAssistantModel(viewModel: vm, dataFolder: folder)
        go(setup, to: .models)
        setup.port = "9100"
        setup.confirm()
        XCTAssertEqual(vm.profiles.count, 1)
        XCTAssertEqual(vm.profiles[0].id, id)
        XCTAssertEqual(vm.profiles[0].baseURL, "https://studio.local:9100/api")
        XCTAssertEqual(vm.profiles[0].name, "Mein Server")
        XCTAssertEqual(vm.profiles[0].contextSizeOverride, 65_536)
    }

    func testOtherServerAddsAProfileInsteadOfReplacing() {
        let vm = makeViewModel(existing: true)
        let old = vm.profiles[0]
        let setup = SetupAssistantModel(viewModel: vm, dataFolder: folder)
        go(setup, to: .models)
        setup.choose(SetupServer.omlx)
        XCTAssertEqual(setup.port, "8072")
        setup.confirm()
        XCTAssertEqual(vm.profiles.first, old, "Das alte Profil bleibt unverändert")
        XCTAssertEqual(vm.profiles.count, 2)
        XCTAssertEqual(vm.activeProfile?.provider, .omlx)
        XCTAssertEqual(vm.activeProfile?.baseURL, "http://studio.local:8072")
    }

    func testSkippingChangesNothing() {
        let vm = makeViewModel(existing: true)
        let look = vm.appearance, language = vm.appLanguage, font = vm.chatFontSize
        defer { vm.appLanguage = language; vm.appearance = look }
        let profiles = vm.profiles, research = vm.research, url = vm.searxngURL
        let features = Set(Feature.allCases.filter { FeatureSwitches.isOn($0, vm) })
        let setup = SetupAssistantModel(viewModel: vm, dataFolder: folder)
        setup.confirm()
        XCTAssertEqual(setup.step, .appearance)
        vm.appearance.accent = vm.appearance.accent == .ocean ? .violet : .ocean
        vm.appLanguage = language == .german ? .english : .german
        vm.chatFontSize = 1.4
        setup.skip()
        XCTAssertEqual(vm.appearance, look)
        XCTAssertEqual(vm.appLanguage, language)
        XCTAssertEqual(vm.chatFontSize, font)

        setup.host = "anders"; setup.model = "x"
        setup.skip()
        setup.features = Set(Feature.allCases).subtracting(features)
        setup.skip()
        XCTAssertEqual(setup.features, features, "Übersprungen: Die Folgeschritte richten sich nach dem echten Stand")
        while setup.step != .done { setup.skip() }
        XCTAssertEqual(vm.profiles, profiles)
        XCTAssertEqual(vm.research, research)
        XCTAssertEqual(vm.searxngURL, url)
        XCTAssertEqual(Set(Feature.allCases.filter { FeatureSwitches.isOn($0, vm) }), features)
    }

    func testPythonPhasesFollowTheInstaller() {
        XCTAssertNil(PythonEnvironmentStatus.unknown.phase)
        XCTAssertEqual(PythonEnvironmentStatus.installing(step: "uv bereitstellen").phase, 0)
        XCTAssertEqual(PythonEnvironmentStatus.installing(step: "Umgebung anlegen").phase, 1)
        XCTAssertEqual(PythonEnvironmentStatus.installing(step: "Pakete installieren (12)").phase, 2)
        XCTAssertEqual(PythonEnvironmentStatus.ready(version: "3.12.1").phase, 3)
    }

    // MARK: Bild

    func testSetupSnapshot() async throws {
        let language = Loc.current
        defer { Loc.current = language }
        try Data("{}".utf8).write(to: folder.appendingPathComponent(LegacyMigration.markerFileName))
        let vm = makeViewModel(existing: true)
        vm.appLanguage = .german
        vm.sessions = (0..<143).map { ChatSession(title: "\($0)", messages: [ChatMessage(role: "user", content: "x")]) }
        vm.cards = (0..<27).map { Flashcard(front: "\($0)", back: "b") }
        vm.topics = (0..<16).map { Topic(name: "T\($0)", color: .violet) }
        vm.pythonEnvironmentStatus = .installing(step: "Umgebung anlegen")
        let setups = SetupStep.allCases.map { step in
            let setup = SetupAssistantModel(viewModel: vm, dataFolder: folder)
            setup.features = [.research, .python, .readAloud, .transcription, .tools]
            while setup.step != step { if setup.step == .features { setup.confirm() } else { setup.skip() } }
            return setup
        }
        let scale = 0.62, size = SetupAssistantView.size
        let view = VStack(spacing: 6) {
            ForEach(0..<3) { row in
                HStack(spacing: 6) {
                    ForEach(0..<3) { column in
                        SetupAssistantView(setup: setups[row * 3 + column]) { _ in }
                            .scaleEffect(scale, anchor: .topLeading)
                            .frame(width: size.width * scale, height: size.height * scale, alignment: .topLeading)
                    }
                }
            }
        }
        .background(Color.gray)
        try await SnapshotWindow.show(view, size: NSSize(width: size.width * scale * 3 + 12, height: size.height * scale * 3 + 12))
    }
}
