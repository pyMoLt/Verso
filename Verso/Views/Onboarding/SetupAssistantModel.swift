import Foundation
import Combine

/// Schritte der Einrichtung. Websuche, Python und Stimmen erscheinen nur, wenn die Funktion
/// eingeschaltet ist.
enum SetupStep: Int, CaseIterable, Identifiable {
    case welcome, appearance, models, features, research, python, voices, permissions, done
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .welcome: L("Willkommen")
        case .appearance: L("Aussehen")
        case .models: L("Modelle")
        case .features: L("Funktionen")
        case .research: L("Websuche")
        case .python: L("Python")
        case .voices: L("Stimmen")
        case .permissions: L("Berechtigungen")
        case .done: L("Fertig")
        }
    }
}

/// Wo die Modelle laufen (ohne Servernamen in der ersten Auswahl).
enum SetupPlace: String, CaseIterable, Identifiable {
    case thisMac, remote, later
    var id: String { rawValue }
    var title: String {
        switch self {
        case .thisMac: L("Auf diesem Mac")
        case .remote: L("Auf einem anderen Rechner")
        case .later: L("Später")
        }
    }
    var icon: String {
        switch self {
        case .thisMac: "desktopcomputer"
        case .remote: "network"
        case .later: "clock"
        }
    }
}

/// Welcher Server die Modelle bereitstellt.
enum SetupServer: String, CaseIterable, Identifiable {
    case omlx, ollama, lmStudio, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .omlx: "oMLX"
        case .ollama: "Ollama"
        case .lmStudio: "LM Studio"
        case .custom: L("Eigener Endpunkt")
        }
    }
    var provider: EndpointProvider {
        switch self {
        case .omlx: .omlx
        case .ollama: .ollama
        case .lmStudio: .lmStudioNative
        case .custom: .openAICompatible
        }
    }
    var defaultPort: Int? {
        switch self {
        case .omlx: 8072
        case .ollama: 11434
        case .lmStudio: 1234
        case .custom: nil
        }
    }
    var defaultModel: String {
        switch self {
        case .omlx: EndpointProfile.recommendedOMLXModel
        case .ollama: "llama3.2"
        case .lmStudio, .custom: "local-model"
        }
    }
    static func from(_ provider: EndpointProvider) -> SetupServer {
        switch provider {
        case .omlx: .omlx
        case .ollama: .ollama
        case .lmStudioNative: .lmStudio
        default: .custom
        }
    }
}

/// Eingaben und Ablauf der Einrichtung. „Weiter“ schreibt den Schritt in die Einstellungen,
/// „Überspringen“ lässt sie, wie sie sind. Nur das Aussehen wirkt sofort (Live-Vorschau) und
/// geht beim Überspringen zurück.
@MainActor
final class SetupAssistantModel: ObservableObject {
    /// Höher zählen, wenn auch bestehende Installationen die Einrichtung noch einmal sehen sollen.
    static let currentVersion = 5

    enum Origin: Equatable {
        case new
        /// Aus LernAssist übernommen (Markierung im Datenordner).
        case migrated(chats: Int, cards: Int, topics: Int)
        /// Verso war schon eingerichtet.
        case existing(chats: Int, cards: Int, topics: Int)
    }

    let viewModel: ChatViewModel
    let origin: Origin

    @Published private(set) var step: SetupStep = .welcome

    // Modelle
    @Published var place: SetupPlace = .thisMac
    @Published private(set) var server: SetupServer = .omlx
    @Published var host = "127.0.0.1" { didSet { connectionResult = nil } }
    @Published var port = "8072" { didSet { connectionResult = nil } }
    /// Volle Adresse für „Eigener Endpunkt“.
    @Published var customURL = "" { didSet { connectionResult = nil } }
    @Published var apiKey = "" { didSet { connectionResult = nil } }
    @Published var model = EndpointProfile.recommendedOMLXModel { didSet { if model != oldValue { readVision() } } }
    @Published var sendsImages = true
    /// Arbeitsweise für das gewählte Modell; „Modell prüfen“ schlägt eine vor.
    @Published var answerMode: AnswerMode = .agentic
    @Published private(set) var modelCheck: ModelCheck?
    @Published private(set) var modelCheckFailed = false
    @Published private(set) var isCheckingModel = false
    @Published private(set) var connectionResult: ConnectionDiagnosis?
    @Published private(set) var isTesting = false

    // Funktionen und Websuche
    @Published var features: Set<Feature> = []
    @Published var searxngHost = "127.0.0.1" { didSet { searxngReachable = nil } }
    @Published var searxngPort = "8082" { didSet { searxngReachable = nil } }
    @Published private(set) var searxngReachable: Bool?
    @Published var sources: Set<ResearchSource> = []
    @Published var contactEmail = ""

    /// Bestehendes Profil, aus dem vorbelegt wurde: Der Schritt ändert nur die gezeigten Felder.
    private var originalProfile: EndpointProfile?
    private let freshProfileID = UUID()
    private var reportedVision: [String: Bool] = [:]
    /// Protokoll und Pfad der vorhandenen Adressen (z. B. https hinter einem Proxy) bleiben erhalten.
    private var serverScheme = "http", serverPath = ""
    private var searxngScheme = "http", searxngPath = ""
    private var savedLook: (appearance: AppearanceSettings, theme: String, language: AppLanguage, fontSize: Double)?

    init(viewModel: ChatViewModel, dataFolder: URL = AppStorageLocation.root) {
        self.viewModel = viewModel
        let counts = (chats: viewModel.sessions.count(where: { !$0.messages.isEmpty }) + viewModel.archivedSessions.count,
                      cards: viewModel.cards.count, topics: viewModel.topics.count)
        if FileManager.default.fileExists(atPath: dataFolder.appendingPathComponent(LegacyMigration.markerFileName).path) {
            origin = .migrated(chats: counts.chats, cards: counts.cards, topics: counts.topics)
        } else if viewModel.setupCompleted {
            origin = .existing(chats: counts.chats, cards: counts.cards, topics: counts.topics)
        } else {
            origin = .new
        }
        prefill()
    }

    // MARK: Ablauf

    var steps: [SetupStep] {
        SetupStep.allCases.filter { step in
            switch step {
            case .research: features.contains(.research)
            case .python: features.contains(.python)
            case .voices: features.contains(.readAloud) || features.contains(.transcription)
            default: true
            }
        }
    }
    var stepNumber: Int { (steps.firstIndex(of: step) ?? 0) + 1 }

    /// Schritt bestätigen: Eingaben speichern und weiter.
    func confirm() {
        apply(step)
        advance()
    }

    /// Schritt auslassen: nichts ändern.
    func skip() {
        switch step {
        case .appearance: restoreLook()
        case .features: readFeatures()
        default: break
        }
        advance()
    }

    func back() {
        guard let index = steps.firstIndex(of: step), index > 0 else { return }
        enter(steps[index - 1])
    }

    private func advance() {
        guard let index = steps.firstIndex(of: step), index + 1 < steps.count else { return }
        enter(steps[index + 1])
    }

    private func enter(_ next: SetupStep) {
        if next == .appearance {
            savedLook = (viewModel.appearance, viewModel.appTheme, viewModel.appLanguage, viewModel.chatFontSize)
        }
        // SearXNG läuft meist auf demselben Rechner wie die Modelle.
        if next == .research, place == .remote, server != .custom, searxngHost == "127.0.0.1", !trimmed(host).isEmpty,
           case .new = origin {
            searxngHost = trimmed(host)
        }
        step = next
    }

    /// Abschluss: Die Einrichtung erscheint erst mit einer neueren Fassung wieder von selbst.
    func finish() {
        viewModel.setupCompleted = true
        viewModel.setupVersion = Self.currentVersion
        if AppPermissions.allGranted { UserDefaults.standard.set(true, forKey: "hasCompletedPermissionOnboarding") }
        viewModel.saveSettings()
    }

    /// Fehlt für „Weiter“ noch eine Angabe?
    var canConfirm: Bool {
        guard step == .models, place != .later else { return true }
        if server == .custom { return URL(string: trimmed(customURL))?.host != nil }
        return !trimmed(host).isEmpty && Int(trimmed(port)) != nil
    }

    // MARK: Vorbelegung

    private func prefill() {
        if viewModel.setupCompleted, let active = viewModel.activeProfile {
            originalProfile = active
            place = active.isRemote ? .remote : .thisMac
            server = .from(active.provider)
            model = active.model
            apiKey = active.apiKey
            customURL = active.baseURL
            if let parts = URLComponents(string: active.baseURL), let host = parts.host {
                self.host = host
                port = "\(parts.port ?? server.defaultPort ?? (parts.scheme == "https" ? 443 : 80))"
                serverScheme = parts.scheme ?? "http"
                serverPath = parts.path
            }
        }
        if let parts = URLComponents(string: viewModel.searxngURL), let host = parts.host {
            searxngHost = host
            searxngPort = "\(parts.port ?? (parts.scheme == "https" ? 443 : 80))"
            searxngScheme = parts.scheme ?? "http"
            searxngPath = parts.path
        }
        sources = viewModel.research.enabledSources
        contactEmail = viewModel.research.apiContactEmail
        readFeatures()
        // Neu: Die Websuche ist empfohlen, der Schritt dazu folgt gleich.
        if origin == .new { features.insert(.research) }
        readVision()
        connectionResult = nil
    }

    private func readFeatures() {
        features = Set(Feature.allCases.filter { FeatureSwitches.isOn($0, viewModel) })
    }

    /// Bildeingabe: eigene Einstellung, sonst was der Server über das Modell meldet (oMLX).
    private func readVision() {
        sendsImages = viewModel.modelSettings[ModelSettings.key(for: model)]?.vision ?? reportedVision[model] ?? true
        answerMode = viewModel.modelSettings[ModelSettings.key(for: model)]?.answerMode ?? viewModel.defaultAnswerMode
        modelCheck = nil
        modelCheckFailed = false
    }

    // MARK: Modelle

    var modelNames: [String] { (viewModel.cachedModelsByProfile[profileID] ?? []).map(\.id) }

    /// Gleicher Servertyp wie vorher → dasselbe Profil ändern, sonst ein neues anlegen.
    private var profileID: UUID {
        if let originalProfile, SetupServer.from(originalProfile.provider) == server { return originalProfile.id }
        return freshProfileID
    }

    func choose(_ newServer: SetupServer) {
        guard newServer != server else { return }
        server = newServer
        if let originalProfile, SetupServer.from(originalProfile.provider) == newServer {
            model = originalProfile.model
            port = URLComponents(string: originalProfile.baseURL)?.port.map(String.init) ?? port
        } else {
            model = newServer.defaultModel
            if let defaultPort = newServer.defaultPort { port = "\(defaultPort)" }
            serverScheme = "http"; serverPath = ""
        }
        connectionResult = nil
    }

    func choose(_ newPlace: SetupPlace) {
        guard newPlace != place else { return }
        // Die eigene Adresse passt nur zum bisherigen Ort.
        if newPlace == .thisMac { host = "127.0.0.1" }
        if newPlace == .remote, ["127.0.0.1", "localhost"].contains(host) { host = "" }
        place = newPlace
    }

    var serverURL: String {
        if server == .custom { return trimmed(customURL) }
        return "\(serverScheme)://\(trimmed(host)):\(trimmed(port))\(serverPath)"
    }

    var searxngURL: String { "\(searxngScheme)://\(trimmed(searxngHost)):\(trimmed(searxngPort))\(searxngPath)" }

    func buildProfile() -> EndpointProfile {
        var profile: EndpointProfile
        if let originalProfile, originalProfile.id == profileID {
            profile = originalProfile
        } else {
            let isRemote = place == .remote
            var fresh = server == .omlx
                ? (isRemote ? EndpointProfile.omlxRemote(host: trimmed(host)) : EndpointProfile.omlxLocal())
                : EndpointProfile(name: "\(server.title) \(isRemote ? "remote" : "lokal")", baseURL: serverURL,
                                  model: model, isRemote: isRemote, provider: server.provider)
            fresh.model = model
            profile = EndpointProfile(copying: fresh, id: freshProfileID)
        }
        profile.isRemote = place == .remote
        profile.baseURL = serverURL
        profile.apiKey = trimmed(apiKey)
        profile.model = trimmed(model)
        return profile
    }

    func testConnection() async {
        isTesting = true
        defer { isTesting = false }
        let profile = buildProfile()
        let result = await viewModel.diagnoseConnection(profile: profile)
        if server == .omlx, result.isOK {
            for info in await EndpointDiagnostics.omlxStatus(profile) { reportedVision[info.id] = info.supportsVision }
        }
        let ids = modelNames
        if !ids.isEmpty, !ids.contains(model) {
            model = ids.first { $0 == EndpointProfile.recommendedOMLXModel } ?? ids[0]
        }
        readVision()
        connectionResult = result
    }

    func checkModel() async {
        isCheckingModel = true
        defer { isCheckingModel = false }
        modelCheckFailed = false
        do {
            let check = try await viewModel.checkModel(buildProfile())
            modelCheck = check
            answerMode = check.recommendation
        } catch { modelCheckFailed = true }
    }

    func testSearxng() async {
        guard var components = URLComponents(string: searxngURL) else { searxngReachable = false; return }
        components.path = (components.path.hasSuffix("/") ? components.path : components.path + "/") + "search"
        components.queryItems = [URLQueryItem(name: "q", value: "test"), URLQueryItem(name: "format", value: "json")]
        guard let url = components.url else { searxngReachable = false; return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        let status = (try? await URLSession.shared.data(for: request)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
        searxngReachable = status == 200
    }

    // MARK: Übernehmen

    private func apply(_ step: SetupStep) {
        switch step {
        case .models: applyModels()
        case .features:
            for feature in Feature.allCases where FeatureSwitches.isOn(feature, viewModel) != features.contains(feature) {
                FeatureSwitches.set(feature, features.contains(feature), viewModel)
            }
        case .research:
            if !trimmed(searxngHost).isEmpty { viewModel.searxngURL = searxngURL }
            viewModel.research.enabledSources = sources
            viewModel.research.apiContactEmail = trimmed(contactEmail)
        case .welcome, .appearance, .python, .voices, .permissions, .done:
            break
        }
        viewModel.saveSettings()
    }

    private func applyModels() {
        guard place != .later else { return }
        let profile = buildProfile()
        if let index = viewModel.profiles.firstIndex(where: { $0.id == profile.id }) {
            viewModel.profiles[index] = profile
            viewModel.activeProfileID = profile.id
        } else if let index = viewModel.profiles.firstIndex(where: { $0.baseURL == profile.baseURL }) {
            viewModel.profiles[index].apiKey = profile.apiKey
            viewModel.profiles[index].model = profile.model
            viewModel.activeProfileID = viewModel.profiles[index].id
        } else {
            viewModel.addProfile(profile, makeActive: true)
        }
        let key = ModelSettings.key(for: profile.model)
        var settings = viewModel.modelSettings[key] ?? ModelSettings()
        settings.vision = sendsImages ? nil : false
        settings.answerMode = answerMode == viewModel.defaultAnswerMode ? nil : answerMode
        viewModel.modelSettings[key] = settings.isEmpty ? nil : settings
        viewModel.refreshContextWindowForActiveProfile()
    }

    private func restoreLook() {
        guard let savedLook else { return }
        viewModel.appearance = savedLook.appearance
        viewModel.appTheme = savedLook.theme
        viewModel.appLanguage = savedLook.language
        viewModel.chatFontSize = savedLook.fontSize
    }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension ChatViewModel {
    /// Einmal für jede Fassung – auch nach der Übernahme aus LernAssist.
    var needsSetup: Bool { setupVersion < SetupAssistantModel.currentVersion }
}

extension PythonEnvironmentStatus {
    /// Fortschritt in drei Etappen: 0 Laufzeit, 1 Umgebung, 2 Pakete, 3 fertig.
    var phase: Int? {
        switch self {
        case .unknown, .failed: return nil
        case .ready: return 3
        case .installing(let step):
            if step.hasPrefix("Pakete") { return 2 }
            if step.hasPrefix("Umgebung") { return 1 }
            return 0
        }
    }
}

extension SpeechModelID {
    /// Empfohlene Vorlese-Modelle je Sprache, das einfachste zuerst (ohne Konto nutzbar).
    static func recommended(for language: SpeechLanguage) -> [SpeechModelID] {
        switch language {
        case .de, .fr, .es: [.supertonic3, .phonon40m]
        case .en: [.supertonic3, .phonon31m]
        case .it: [.supertonic3, .pocket]
        }
    }
}
