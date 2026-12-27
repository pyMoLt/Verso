import Foundation
import SwiftUI
import AppKit
import Combine
import os

/// Eine Folgefrage/ein Screenshot, die/der während einer laufenden Modell-Antwort abgeschickt
/// wurde. Wird nicht sofort gesendet (das würde den laufenden Stream killen und den KV-Cache-
/// Vorteil der Konversation zunichtemachen), sondern angezeigt und automatisch nachgereicht,
/// sobald die aktuelle Generierung fertig ist.
struct QueuedMessage: Identifiable {
    let id = UUID()
    var text: String
    var imageBase64: String?
    /// Chat, in den die Nachricht abgeschickt wurde – sie wird nur dort nachgereicht.
    var sessionId: UUID? = nil
}

// MARK: - ViewModel

class ChatViewModel: ObservableObject, @unchecked Sendable {
    @Published var sessions: [ChatSession]
    @Published var archivedSessions: [ChatSession] = []
    /// Chats, die gelöscht wurden, aber noch nicht endgültig entfernt sind – Löschen (egal ob aktiv
    /// oder archiviert) landet zuerst hier, bevor es wirklich unwiderruflich wird.
    @Published var trashedSessions: [ChatSession] = []
    @Published var customArchiveFolders: [String] = []
    /// Aktive Chats nach so vielen Tagen ohne Aktivität archivieren (0 = nie).
    @Published var autoArchiveDays: Int = 7
    /// Preserve Thinking: Thinking früherer Antworten unverändert an das Modell zurückgeben.
    @Published var preserveThinking: Bool = true
    /// Schwierigkeit der Abfragen im Chat – steht als feste Zeile in den Tool-Regeln.
    @Published var quizDifficulty: StudyDifficulty = .medium {
        didSet { ToolRegistry.shared.quizDifficulty = quizDifficulty }
    }
    /// Schwierigkeit erzeugter Karteikarten (Generierungs-Auftrag).
    @Published var flashcardDifficulty: StudyDifficulty = .medium
    /// Python-Downloads (coding_sandbox → downloads): Größenlimit und dauerhaft erlaubte Domains.
    @Published var pythonDownloadMaxMB: Int = 25 {
        didSet { CodingEnvironment.shared.limits.downloadMaxMB = pythonDownloadMaxMB }
    }
    @Published var downloadAllowedDomains: [String] = []
    @Published var htmlLibraryDomains: [String] = []
    /// Darstellung. `Theme.current` spiegelt sie für die DS-Farben.
    @Published var appearance = AppearanceSettings() {
        didSet { Theme.current = appearance }
    }
    /// Einstellungen pro Modell (Reiter „Modelle“). Die Registry spiegelt sie für den Request-Builder.
    @Published var modelSettings: [String: ModelSettings] = [:] {
        didSet { ModelSettingsRegistry.shared.update(modelSettings) }
    }
    /// Sprache der Oberfläche. `Loc.current` spiegelt sie für `L(…)`.
    @Published var appLanguage: AppLanguage = .english {
        didSet {
            Loc.current = appLanguage
            NotificationCenter.default.post(name: .appLanguageChanged, object: nil)
        }
    }
    @Published var pythonInternetEnabled: Bool = true {
        didSet { CodingEnvironment.shared.limits.internetEnabled = pythonInternetEnabled }
    }
    @Published var pythonMaxDownloadsPerRun: Int = 10 {
        didSet { CodingEnvironment.shared.limits.maxDownloadsPerRun = pythonMaxDownloadsPerRun }
    }
    @Published var pythonDownloadTypes: [DownloadFileType] = DownloadFileType.defaults {
        didSet { CodingEnvironment.shared.limits.downloadTypes = pythonDownloadTypes }
    }
    /// Ziel-Behaltensrate der Karteikarten-Wiederholung (FSRS), 0,80–0,97.
    @Published var flashcardRetention: Double = 0.9
    /// Einrichtungs-Assistent abgeschlossen.
    @Published var setupCompleted: Bool = false
    /// Durchlaufene Fassung der Einrichtung (`SetupAssistantModel.currentVersion`).
    @Published var setupVersion: Int = 0
    /// Fehlerlog: falsche Quizantworten und vergessene Karten (siehe MistakeLog.swift).
    @Published var mistakes: [MistakeEntry] = MistakeStore.load()
    /// Anzahl fälliger Karteikarten – zwischengespeichert statt bei jedem Neuzeichnen über alle
    /// Chats inkl. Archiv zu zählen (siehe refreshFlashcardIndex()).
    @Published var dueFlashcardsCount = 0
    /// Kurzer Hinweis nach „Als Karte merken“ (mit Rückgängig).
    @Published var flashcardNotice: FlashcardNotice?
    /// Grund, warum der letzte unsichtbare Prompt (Karten, Quiz, Zusammenfassung …) scheiterte.
    var lastInvisiblePromptError: String?
    /// Zeitpunkte, zu denen Karten fällig werden – für den Zähler ohne Durchlauf aller Chats.
    var flashcardDueDates: [Date] = []
    var flashcardRefreshTimer: Timer?
    /// Themen. Gespeichert in topics.json, siehe ChatViewModel+Topics.swift.
    @Published var topics: [Topic] = []
    /// Nach dem Umzug aus Fach-Etiketten: Anzahl neu entstandener Themen für den Hinweis.
    @Published var topicMigrationNotice: Int?
    /// Gelöschte Themen (`topics-trash.json`), siehe ChatViewModel+TopicArchive.swift.
    @Published var trashedTopics: [TrashedTopic] = TopicTrashStore.load()
    /// Gelöschte Karten (`cards-trash.json`), 30 Tage wiederherstellbar.
    @Published var trashedCards: [TrashedCard] = CardTrashStore.load()
    /// Beim Start automatisch archivierte Themen, für den Hinweis im Chat.
    @Published var autoArchivedTopicNames: [String] = []
    /// Fällige Karten je Thema (für Seitenleiste und Themenseite), ohne Thema unter `nil`.
    @Published var dueCountsByTopic: [UUID?: Int] = [:]
    /// Alle Karten aus den Themen-Stapeln (siehe ChatViewModel+Cards.swift).
    @Published var cards: [Flashcard] = []
    /// Wiederholungs-Protokoll (Statistik, Tageslimits).
    var reviewLog: [ReviewLogEntry] = []
    /// Laufende Lernrunde im Bereich „Lernen“.
    @Published var reviewSession: ReviewSession?
    /// Kartenbrowser: auf einen Chat eingeschränkt (z. B. über „Karten“ im Chat-Kopf).
    @Published var cardBrowserSessionFilter: UUID?
    /// Suchtext, mit dem der Kartenbrowser aus der Seitenleiste geöffnet wird.
    @Published var cardBrowserSearch: String?
    /// Bereich, den „Lernen“ gerade zeigt (alle Themen, ein Thema, ohne Thema).
    @Published var learnScope: LearnScope = .all
    /// Wo die Seitenleiste steht: alle Chats, ein geöffnetes Thema oder „Ohne Thema“.
    @Published var sidebarScope: SidebarScope = .all
    /// Suchfeld der Seitenleiste: Themen oder Chats.
    @Published var sidebarSearchMode: SidebarSearchMode = .topics
    /// „Alle Themen“ in der Seitenleiste aufgeklappt.
    @Published var sidebarShowsAllTopics = false
    /// „Alle Themen …“ auf der Startseite: Der Filter der Themenliste nimmt den Fokus und setzt es zurück.
    @Published var focusesTopicFilter = false
    @Published var focusesSidebarSearch = false
    /// Probeklausuren (`exams/`), neueste zuerst.
    @Published var exams: [ExamSession] = ExamStore.loadAll()
    /// Glossare je Thema, beim ersten Zugriff geladen (`glossary/`).
    @Published var glossaries: [UUID: [GlossaryEntry]] = [:]
    /// Themen, deren Glossar gerade aktualisiert wird.
    @Published var glossaryUpdating: Set<UUID> = []
    /// Neue Antworten je Thema seit dem letzten Glossar-Durchgang (gebündelt).
    var glossaryPendingAnswers: [UUID: Int] = [:]
    /// Chats, deren Erklärung gerade geprüft wird (Erklär's mir zurück).
    @Published var explainBackChecking: Set<UUID> = []
    /// Was das Hauptfenster gerade zeigt. Einstellungen, Archiv und Papierkorb öffnen im Fenster.
    /// Siehe ChatViewModel+Navigation.swift.
    @Published var route: AppRoute = .chat
    /// Verlauf der Ziele für „Zurück“ (Esc, ⌘[).
    var routeHistory: [AppRoute] = []
    /// Scrollstand der offenen Einstellungsseite; überlebt den Neuaufbau bei Sprach- oder Farbwechsel.
    var settingsScroll: (tab: String, y: CGFloat)?
    /// Dialog über dem Fenster (ersetzt Sheets am Panel).
    @Published var overlay: AppOverlay?
    @Published var activeSessionId: UUID
    @Published var isStreaming: Bool = false {
        didSet {
            // Sobald eine Generierung endet (normal fertig oder mit Fehler – nicht bei
            // Nutzer-Abbruch oder fehlgeschlagenem Runden-Start, siehe suppressQueueAutoAdvance),
            // wird automatisch die nächste gequeute Nachricht nachgereicht, statt dass der Nutzer
            // sie manuell erneut abschicken muss.
            if oldValue && !isStreaming {
                persistStreamedSessionIfInactive()
            }
            if oldValue && !isStreaming && !suppressQueueAutoAdvance {
                sendNextQueuedMessageIfAny()
            }
        }
    }
    /// Nachrichten, die während einer laufenden Antwort abgeschickt wurden und auf ihre Reihe warten.
    @Published var queuedMessages: [QueuedMessage] = []
    @Published var learningStyle: LearningStyle = .beginner
    /// Custom-Prompts je Lernmodus, persistiert in settings.json.
    @Published var customPrompts: [String: String] = [:]
    /// Websuche via Tool-Calling aktivieren
    @Published var searchEnabled: Bool = false
    /// SearXNG-Basis-URL (auf diesem Mac z.B. http://127.0.0.1:8082)
    @Published var searxngURL: String = "http://127.0.0.1:8082" {
        didSet {
            // Adresse des aktiven Katalog-Eintrags mitführen (z. B. aus dem Einrichtungs-Assistenten).
            guard searxngURL != oldValue,
                  let index = searxngServers.firstIndex(where: { $0.id == activeSearXNGServerID }),
                  searxngServers[index].url != searxngURL else { return }
            searxngServers[index].url = searxngURL
        }
    }
    /// Katalog der Such-Server; der aktive liefert `searxngURL` und die Anmeldung.
    @Published var searxngServers: [SearXNGServer] = []
    @Published var activeSearXNGServerID: UUID?
    /// Verbindungswächter (Einstellungen → Erweitert).
    @Published var connectionWatchEnabled = true
    @Published var connectionWatchSystemNotices = true
    /// Maximale Zeichenanzahl für das browse_url Tool (Standard 10.000)
    @Published var maxBrowseCharacters: Int = 10000
    /// Maximale aufeinanderfolgende Tool-Runden pro Modell-Turn (konfigurierbar, Standard 8).
    @Published var maxToolRounds: Int = 8
    /// Hintergrund-Aufgaben
    @Published var autoLabelingEnabled: Bool = true
    @Published var autoImageToTextEnabled: Bool = true
    @Published var extractImagesFromPDF: Bool = true
    @Published var imageExtractionDetail: String = "Normal"
    @Published var appTheme: String = "System"
    /// Schriftgröße der ganzen App als Faktor (0.8…1.5): Chat, Eingabe, Seitenleiste, Einstellungen.
    @Published var chatFontSize: Double = 1.0 { didSet { Theme.fontScale = chatFontSize } }
    /// Dock-Symbol aus. Dock oder Menüleiste: Eines von beiden bleibt immer an, sonst ließe sich
    /// Verso nur noch über einen Kurzbefehl öffnen.
    @Published var isMenuBarApp: Bool = false {
        didSet { if isMenuBarApp, !showMenuBarIcon { showMenuBarIcon = true } }
    }
    /// Hauptfenster immer im Vordergrund (Darstellung → Fenster). Umschalten baut das Fenster neu auf
    /// (AppDelegate.applyWindowMode).
    @Published var alwaysOnTop: Bool = true
    /// Farbfeld folgt der Themenfarbe (Darstellung).
    @Published var colorFieldFollowsTopic: Bool = true
    /// Erinnerung ans Lernen (Lernmodus → Erinnerung), Standard aus.
    @Published var reminderEnabled: Bool = false {
        didSet { if reminderEnabled != oldValue { rescheduleLearningReminder() } }
    }
    /// Uhrzeit der Erinnerung in Minuten nach Mitternacht.
    @Published var reminderMinutes: Int = 18 * 60 {
        didSet { if reminderMinutes != oldValue { rescheduleLearningReminder() } }
    }
    /// Erinnerungen wurden in diesem Lauf geplant (nur dann beim Ausschalten aufräumen).
    var reminderScheduled = false
    /// Chats automatisch einem Thema zuordnen (Lernen → Themen).
    @Published var autoAssignTopics: Bool = true
    /// Glossar im Hintergrund sammeln (Lernen → Themen).
    @Published var autoGlossary: Bool = true
    /// Automatische Plätze für zuletzt genutzte Themen oben in der Seitenleiste (0–10).
    @Published var recentTopicSlots: Int = 5
    @Published var topicSortOrder: TopicSortOrder = .name
    /// Themen automatisch archivieren: Tage nach der Prüfung bzw. ohne Aktivität (0 = aus).
    @Published var topicArchiveAfterExamDays: Int = 30
    @Published var topicArchiveInactiveDays: Int = 90
    /// Funktionen → MCP-Server und CLI.
    @Published var mcpEnabled: Bool = true {
        didSet { if mcpEnabled != oldValue { syncMCPTools() } }
    }
    /// Eingetragene MCP-Server.
    @Published var mcpServers: [MCPServerConfig] = [] {
        didSet { if mcpServers != oldValue { syncMCPTools() } }
    }
    /// Funktionen → Vorlesen: ohne Schalter keine Knöpfe, keine Leiste.
    @Published var readAloudEnabled: Bool = true {
        didSet { if !readAloudEnabled, oldValue { ReadAloudController.shared.stop() } }
    }
    /// Funktionen → Transkription: ohne Schalter kein Mikrofon, keine Audiodateien.
    @Published var transcriptionEnabled: Bool = true
    @Published var readAloudSettings = ReadAloudSettings() {
        didSet { applyReadAloudSettings() }
    }
    @Published var transcriptionModel: SpeechModelID? { didSet { applyTranscriptionSettings() } }
    @Published var transcriptionLanguage: SpeechLanguage? { didSet { applyTranscriptionSettings() } }
    @Published var transcriptionUnloadPolicy: ModelUnloadPolicy = .afterIdle {
        didSet {
            let policy = transcriptionUnloadPolicy
            Task { await TranscriptionService.shared.setUnloadPolicy(policy) }
        }
    }
    /// Symbol in der Menüleiste, auch zusätzlich zum Dock. Wird es ohne Dock-Symbol ausgeschaltet,
    /// kommt das Dock-Symbol zurück.
    @Published var showMenuBarIcon: Bool = false {
        didSet { if !showMenuBarIcon, isMenuBarApp { isMenuBarApp = false } }
    }
    @Published var menuBarClick: MenuBarClick = .overview
    /// Feinwerte (Einstellungen, jeweils unter „Erweitert“).
    @Published var tuning = Tuning() { didSet { Tuning.current = tuning } }
    @Published var overlaySettings = OverlaySettings()
    @Published var overlayEnabled = true
    /// Vollständige oder schlichte Oberfläche (Darstellung).
    @Published var interfaceMode: InterfaceMode = .full { didSet { if interfaceMode != oldValue { interfaceModeChanged() } } }
    @Published var simplifiedChatMode: SimplifiedChatMode = .save { didSet { if simplifiedChatMode != oldValue { simplifiedChatModeChanged() } } }
    /// Energiemodus der Hilfsmodelle (Einstellungen → Leistung & Energie).
    @Published var energy = EnergySettings() { didSet { PowerManager.shared.settings = energy } }
    /// Die laufende Frage kommt aus dem Overlay und soll ohne Denken beantwortet werden.
    var asksWithoutThinking = false
    /// Best-effort "Thinking" für Hintergrund-Jobs deaktivieren (siehe sendInvisiblePrompt) –
    /// hilft z.B. bei Qwen3-artigen Modellen, Titel-/Bild-/Zusammenfassungs-Jobs nicht unnötig
    /// lange über einen internen Denkprozess laufen zu lassen.
    @Published var disableThinkingForBackgroundJobs: Bool = false

    // MARK: - Konfigurierbare Werte (Einstellungen → Erweitert)
    /// Auto-Kompakt-Angebot: „Zusammenfassen"-Chip in der Chat-Leiste, wenn der Chat lang wird.
    @Published var autoCompactSuggestionsEnabled: Bool = true
    /// Schwellwert (0...1) des geschätzten Kontext-Füllstands für das Angebot.
    @Published var autoCompactThreshold: Double = 0.75
    @Published var compactSummaryTokens: Int = 6_000
    @Published var compactKeepLastMessages: Int = 2
    /// Websuche: Quellen, Reranker, Budgets (Einstellungen → Recherche).
    @Published var research = ResearchSettings() {
        didSet { if research != oldValue { syncResearchConfiguration() } }
    }
    /// Python-Pakete für coding_sandbox ohne Rückfrage installieren.
    @Published var autoInstallPythonPackages = false {
        didSet { CodingEnvironment.shared.autoInstallPackages = autoInstallPythonPackages }
    }
    /// Zustand der eigenen Python-Umgebung (Einstellungen → Tools).
    @Published var pythonEnvironmentStatus: PythonEnvironmentStatus = .unknown

    /// Exa-API-Key (Schlüsselbund). Leer = kostenlose Stufe.
    @Published var exaAPIKey: String = KeychainStore.secret(account: "exa") {
        didSet {
            guard exaAPIKey != oldValue else { return }
            KeychainStore.setSecret(exaAPIKey, account: "exa")
            syncResearchConfiguration()
        }
    }
    /// Brave-Search-API-Key (Schlüsselbund). Erforderlich, damit die Quelle `.brave` aktiv wird.
    @Published var braveAPIKey: String = KeychainStore.secret(account: "brave") {
        didSet {
            guard braveAPIKey != oldValue else { return }
            KeychainStore.setSecret(braveAPIKey, account: "brave")
            syncResearchConfiguration()
        }
    }
    /// Bevorzugte Untertitel-Sprache für den YouTube-Import (BCP-47-Kurzcode, "" = erste Spur).
    @Published var youtubeSubtitleLanguage: String = "de"
    /// Max. Zeichen, die ein YouTube-Transkript in den Chat-Kontext einbringt.
    @Published var youtubeTranscriptCharLimit: Int = 30_000

    // MARK: - Erweiterte Parameter (Tools, Recherche, Lernen, Modelle, Dokumente)
    @Published var pythonSandboxTimeout: Double = 150 {
        didSet { CodingEnvironment.shared.limits.sandboxTimeout = pythonSandboxTimeout }
    }
    @Published var pythonMaxOutputCharacters: Int = 10_000 {
        didSet { CodingEnvironment.shared.limits.maxOutputCharacters = pythonMaxOutputCharacters }
    }
    /// Arbeitsordner eines Chats beim Archivieren und Löschen zurücksetzen.
    @Published var workspaceResetOnArchive = true
    /// Arbeitsordner nach so vielen Tagen ohne Nutzung zurücksetzen (0 = nie).
    @Published var workspaceUnusedDays = 30
    /// Bildverständnis je Modell, wie es der Server meldet (Schlüssel: `ModelSettings.key`).
    var knownVision: [String: Bool] = [:]
    /// Profil, das die laufende Antwort liefert (bei einem Ausfall das Ersatz-Profil).
    var answeringProfile: EndpointProfile?
    @Published var pythonMaxScriptVersions: Int = 10 {
        didSet { CodingEnvironment.shared.limits.maxScriptVersions = pythonMaxScriptVersions }
    }
    @Published var pythonPlotDpi: Int = 150 {
        didSet { CodingEnvironment.shared.limits.plotDpi = pythonPlotDpi }
    }
    @Published var documentCacheDuration: Double = 600 {
        didSet { DocumentCache.defaultDuration = documentCacheDuration }
    }
    @Published var flashcardAgainDelayMinutes: Int = 10
    @Published var flashcardCardsPerResponse: Int = 3
    @Published var titleRefinementTurns: Int = 3
    @Published var documentImageBudget: Int = 12
    @Published var inlineExplainRadius: Int = 400

    // MARK: - Endpunkt-Profile
    @Published var profiles: [EndpointProfile] = []
    @Published var activeProfileID: UUID?
    @Published var fallbackProfileID: UUID?
    /// True während die aktuelle Antwort über das Fallback-Profil läuft (Remote nicht erreichbar).
    @Published var isUsingFallback: Bool = false
    /// Wenn true, werden alle Bilder im Verlauf (nicht nur das neueste) erneut mitgeschickt.
    @Published var keepMultipleImagesInHistory: Bool = false
    /// Belegbare Tastenkombinationen je Aktion (HotkeyAction → Hotkey).
    @Published var hotkeys: [HotkeyAction: Hotkey] = Dictionary(
        uniqueKeysWithValues: Hotkey.defaultMap.map { ($0.key, $0.value) }
    )
    /// Live-Telemetrie in einem eigenen ObservableObject: Der 5-Hz-Ticker während des Streamings
    /// invalidiert so nur die Telemetrie-Kapsel statt der kompletten ChatView.
    let telemetry = TelemetryStore()
    /// Aktuellste Metriken (Tokens, Tok/s, Cache) aus dem letzten Streaming-Chunk.
    var currentMetrics: ChatMetrics {
        get { telemetry.metrics }
        set { telemetry.metrics = newValue }
    }
    /// Statusnachricht für Hintergrund-Jobs (z.B. "Prozessiere Bilder..."), nil wenn inaktiv
    @Published var backgroundJobStatus: String?
    /// LM Studio Verbindungs-/Lade-Status für UI-Badge (nur bei lokalem LM Studio-Profil relevant)
    @Published var lmStudioStatus: LMStudioStatus = .idle
    /// Das Hauptmodell, das LMStudioModelManager aktuell für uns "acquired" hält (siehe sendMessage).
    /// Bewusst OHNE den kurzen Idle-Unload-Timer, den das Hintergrund-Helfermodell nutzt – das
    /// Hauptmodell soll während der aktiven Konversation durchgehend geladen bleiben (jedes
    /// Entladen zwischen zwei Nachrichten würde sowohl die Ladezeit erneut fällig machen als auch
    /// den serverseitigen KV-Cache für die Konversation zerstören). Wird nur beim tatsächlichen
    /// Profil-/Modellwechsel freigegeben, damit nicht mehrere ausprobierte Modelle dauerhaft im
    /// RAM bleiben.
    var heldMainModel: (instanceId: String, modelId: String, baseURL: String, apiKey: String)?

    var activeProfile: EndpointProfile? {
        profiles.first(where: { $0.id == activeProfileID }) ?? profiles.first
    }

    /// Laufender Stream (LLMClient). Canceln beendet auch den Netzwerk-Request.
    var currentStreamTask: Task<Void, Never>?
    /// Generations-Token des aktiven Antwort-Durchlaufs: Jede logische Antwort-Runde bekommt eine neue
    /// UUID, cancelStreaming() rotiert sie. Verspätet eintreffende Callbacks (Retry, Fallback nach dem
    /// Laden eines Modells, abgebrochener Tool-Task) prüfen gegen dieses Token und fassen den Zustand
    /// eines neueren Durchlaufs nicht an.
    var streamGeneration = UUID()
    /// Geplanter Retry-/Fallback-Stream, als Task-Handle gespeichert, damit cancelStreaming() ihn
    /// stoppen kann.
    var pendingStreamRetryTask: Task<Void, Never>?
    /// Unterdrückt das automatische Nachreichen der nächsten wartenden Nachricht nach Nutzer-Abbruch
    /// oder gescheitertem Start. Normal beendete Runden reichen weiter nach.
    var suppressQueueAutoAdvance = false
    /// Chat der laufenden Antwort: Der Autosave schreibt nur den aktiven Chat – endet eine Antwort,
    /// während ein anderer Chat offen ist, wird ihr Chat hier nachträglich gesichert.
    var streamingSessionId: UUID?

    func persistStreamedSessionIfInactive() {
        guard let id = streamingSessionId else { return }
        streamingSessionId = nil
        guard id != activeSessionId, let session = sessions.first(where: { $0.id == id }) else { return }
        SessionStore.shared.save(session)
    }
    /// IDs des laufenden Streams – erlaubt cancelStreaming(), gepufferte Chunks vor dem Abbruch
    /// noch in die Nachricht zu schreiben, damit bereits gestreamter Text nicht verloren geht.
    var currentStreamIds: (sessionId: UUID, targetMsgId: UUID)?
    /// Task, der gerade Tool-Results einsammelt und den Folge-Stream startet (siehe handleFinished).
    /// Muss von cancelStreaming() mit abgebrochen werden – sonst startete er nach dem Abbruch
    /// heimlich einen neuen Stream, während die UI bereits "idle" zeigte.
    var toolContinuationTask: Task<Void, Never>?
    /// Verhindert endlose Tool-Calling-Rekursion. Der Wert bleibt in den Settings begrenzt,
    /// damit ein fehlerhafter Server/Prompt den Turn nicht unbegrenzt offen hält.
    var agentLoop = AgentLoop()
    /// Arbeitsweise, wenn das Modell keine eigene hat (Einstellungen → Modelle → Modell & KI).
    @Published var defaultAnswerMode: AnswerMode = .agentic
    /// Arbeitsweisen, in denen das Modell nicht denken soll (Standard: überall an).
    @Published var modesWithoutThinking: [AnswerMode] = []
    /// Server der Hintergrundaufgaben; `nil` = derselbe wie beim Hauptmodell.
    @Published var backgroundProfileID: UUID?
    @Published var backgroundModelSource: BackgroundModelSource = .sameEndpoint
    @Published var localBackgroundModelID: LocalBackgroundModelID?
    /// Denken bei „Text erklären“; `.serverDefault` = wie beim Modell eingestellt.
    @Published var explainThinking: ThinkingMode = .off
    var rejectedParametersObserver: NSObjectProtocol?
    /// Modell, bei dem Werkzeuge gerade wiederholt scheitern – der Chat schlägt dann „Geführt“ vor.
    @Published var toolTroubleModel: String?
    /// Fragen in Folge, in denen kein Werkzeug gelang (je Modell; nur diese Sitzung).
    var toolTrouble: [String: Int] = [:]
    /// Geführter Modus: vorgegebener Ablauf der nächsten Nachricht (Knopf oder Befehl).
    var guidedIntent: TaskIntent?
    /// Ablauf der laufenden Antwort.
    var currentIntent: TaskIntent = .none
    /// Thema laufender geführter Abfragen je Chat.
    var guidedQuizTopic: [UUID: String] = [:]
    /// Schon erzeugte, noch nicht gestellte Fragen je Chat: Die nächste Karte erscheint sofort.
    var pendingQuizCards: [UUID: [QuizCard]] = [:]
    /// Ablauf, der nach der Antwort auf eine Rückfrage weitergeht.
    var intentAfterQuestion: [UUID: TaskIntent] = [:]
    /// Die laufende Antwort endete an der Höchstlänge.
    var answerWasTruncated = false
    /// Läuft gerade ein Werkzeug, bricht „Jetzt antworten“ nur dieses ab, nicht die Antwort.
    var toolExecutionTask: Task<[(Int, ToolResult)], Never>?
    /// Verhindert doppelte gleichzeitige Hintergrund-Jobs pro Session/Nachricht.
    var titlingInProgress: Set<UUID> = []
    var describingImages: Set<UUID> = []

    // Performance: Throttling für Streaming-Updates
    var contentBuffer = ""
    var thinkingBuffer = ""
    /// Tool-Call-Deltas wie Text gepuffert: Anbieter, die den Code eines Tool-Aufrufs live streamen,
    /// lösen sonst pro Token einen Neuaufbau der Chat-Ansicht aus.
    var toolDeltaBuffer: [ToolCallInfo] = []
    var updateTimer: AnyCancellable?

    // Client-seitige TPS-Messung & Live-Telemetrie-Sampling (5 Hz)
    var streamStartTime: Date?
    var firstTokenTime: Date?
    var streamedCharCount: Int = 0
    var lastSampleCharCount: Int = 0
    /// Ticks ohne neue Zeichen in Folge (z. B. während oMLX einen Tool-Aufruf puffert).
    var telemetrySilentTicks = 0
    var quietTick = false
    /// Gleitendes Zeitfenster für geglättete Live-Tokenrate (letzte 3–5 Sekunden)
    var rollingTokenSamples: [(time: Date, charCount: Int)] = []
    /// Gecachte Modell-Listen je Endpunkt-Profil (wird bei Start, Profilwechsel und Ping befüllt).
    @Published var cachedModelsByProfile: [UUID: [(id: String, contextWindow: Int?)]] = [:]

    // Persistenz: Autosave & Termination-Flush
    var autosaveCancellable: AnyCancellable?
    /// Debounce-Autosave für alle Einstellungen außerhalb der Profile (siehe setupAutosave).
    var settingsAutosaveCancellable: AnyCancellable?
    var activeSessionCancellable: AnyCancellable?
    var profilesAutosaveCancellable: AnyCancellable?
    var lastAutosavedActiveId: UUID?
    var terminationObserver: Any?
    var themeCancellable: AnyCancellable?
    var flashcardIndexCancellable: AnyCancellable?
    var contextWindowCancellable: AnyCancellable?

    /// Slash-Befehle dieser Instanz: Jede Instanz registriert ihre Befehle mit ihrem eigenen
    /// `weak self`, siehe SlashCommandRegistry.
    let slashCommandRegistry = SlashCommandRegistry()

    /// Auto-Kompakt: true, sobald der aktive Chat sich dem Kontextfenster nähert (> 75 % geschätzter
    /// Füllstand) – die Chat-Leiste bietet dann an, den Chat per /compact zusammenzufassen. Ob der
    /// Verlauf gekürzt wird, entscheidet der Nutzer. Wird nur von refreshCompactionHint() und compact
    /// gesetzt.
    @Published var shouldSuggestCompaction: Bool = false

    init() {
        let restored = SessionStore.shared.loadAllActive()
        if restored.isEmpty {
            let id = UUID()
            self.activeSessionId = id
            self.sessions = [ChatSession(id: id, title: "Neuer Chat")]
        } else {
            self.sessions = restored
            self.activeSessionId = restored[0].id
        }
        self.archivedSessions = SessionStore.shared.loadAllArchived()
        self.trashedSessions = SessionStore.shared.loadAllTrashed()

        loadSettings()
        loadOrMigrateTopics()
        loadOrMigrateDecks()
        setupAutosave()
        lastAutosavedActiveId = activeSessionId
        setupTerminationFlush()
        syncToolRegistry()
        setupSlashCommands()
        autoArchiveOldSessions()
        autoArchiveTopics()
        tidyWorkspacesInBackground()
        if createsTemporaryChats { createNewChat() }
        applyAppTheme()
        // @Published feuert in willSet: den neuen Wert direkt übergeben, sonst wirkt der Wechsel
        // erst beim zweiten Klick (applyAppTheme würde noch den alten Wert lesen).
        themeCancellable = $appTheme.dropFirst().removeDuplicates().sink { [weak self] theme in self?.applyAppTheme(theme) }
        flashcardIndexCancellable = setupFlashcardIndex()

        // Kontextfenster-Größe automatisch abfragen statt der festen 8192-Annahme in der
        // MetricsBar: einmal beim Start, danach bei jedem Profilwechsel. Kein manuelles
        // "Modelle laden" in den Settings mehr nötig.
        refreshContextWindowForActiveProfile()
        // Ebenfalls willSet: erst im nächsten Runloop-Durchlauf lesen, sonst trifft es das alte Profil.
        contextWindowCancellable = $activeProfileID.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            self?.refreshContextWindowForActiveProfile()
            // Der Reranker läuft standardmäßig auf dem Server des Hauptmodells.
            self?.syncResearchConfiguration()
        }

        // LM Studio: beim Start abgleichen, welche Modelle dort schon laufen (z.B. aus einer
        // vorherigen Sitzung noch geladen) – ohne das würde die App beim ersten Senden immer von
        // "nicht geladen" ausgehen und unnötig einen Lade-Request schicken, selbst wenn das Modell
        // längst bereit ist.
        if let profile = activeProfile {
            Task {
                let manager = LMStudioModelManager.shared
                if manager.isLMStudioLocal(profile: profile) {
                    await manager.syncLoadedModels(baseURL: profile.baseURL, apiKey: profile.apiKey)
                }
            }
        }
    }

    deinit {
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
        }
        // Kein Release von heldMainModel in deinit (deinit kann nicht awaiten). Beim Beenden der App gibt
        // setupTerminationFlush() das LM-Studio-Modell frei.
    }

    // MARK: - Persistenz (Sessions)

    /// Verwandelt einen Publisher in ein Void-Änderungssignal ohne das initiale Echo
    /// (Published sendet beim Abonnieren sofort den aktuellen Wert – dropFirst entfernt
    /// genau dieses Echo, echte Änderungen laufen unverändert durch).
    func changedSignal<P: Publisher>(_ publisher: P) -> AnyPublisher<Void, Never> where P.Failure == Never {
        publisher.dropFirst().map { _ in () }.eraseToAnyPublisher()
    }

    /// Speichert Änderungen an `sessions` gedrosselt (1s nach der letzten Änderung), damit
    /// Streaming (mehrere Content-Updates pro Sekunde) nicht bei jedem Zeichen aufs Dateisystem
    /// schreibt. Ein sofortiger Flush erfolgt zusätzlich beim Beenden der App (s. u.).
    func setupAutosave() {
        // Nur die aktive Session schreiben: Alle anderen ändern sich ausschließlich über Pfade, die selbst
        // speichern (togglePin, Archiv/Ordner, Flashcards, ...).
        autosaveCancellable = $sessions
            .dropFirst() // die initiale Zuweisung aus init() muss nicht erneut geschrieben werden
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] sessions in
                guard let self else { return }
                if let active = sessions.first(where: { $0.id == self.activeSessionId }) {
                    SessionStore.shared.save(active)
                }
            }
        // Globaler Einstellungs-Autosave: alle weiteren Einstellungen (nicht nur Profile) mit demselben
        // Debounce wie Profile (1 s). Gespeichert wird immer der komplette Snapshot.
        let settingsChanged: [AnyPublisher<Void, Never>] = [
            changedSignal($learningStyle),
            changedSignal($customPrompts),
            changedSignal($searchEnabled),
            changedSignal($searxngURL),
            changedSignal($searxngServers),
            changedSignal($activeSearXNGServerID),
            changedSignal($connectionWatchEnabled),
            changedSignal($connectionWatchSystemNotices),
            changedSignal($maxBrowseCharacters),
            changedSignal($maxToolRounds),
            changedSignal($keepMultipleImagesInHistory),
            changedSignal($hotkeys),
            changedSignal($autoLabelingEnabled),
            changedSignal($autoImageToTextEnabled),
            changedSignal($extractImagesFromPDF),
            changedSignal($imageExtractionDetail),
            changedSignal($appTheme),
            changedSignal($chatFontSize),
            changedSignal($isMenuBarApp),
            changedSignal($alwaysOnTop),
            changedSignal($colorFieldFollowsTopic),
            changedSignal($reminderEnabled),
            changedSignal($reminderMinutes),
            changedSignal($autoAssignTopics),
            changedSignal($autoGlossary),
            changedSignal($recentTopicSlots),
            changedSignal($topicSortOrder),
            changedSignal($topicArchiveAfterExamDays),
            changedSignal($topicArchiveInactiveDays),
            changedSignal($mcpEnabled),
            changedSignal($mcpServers),
            changedSignal($readAloudEnabled),
            changedSignal($transcriptionEnabled),
            changedSignal($readAloudSettings),
            changedSignal($transcriptionUnloadPolicy),
            changedSignal($transcriptionModel),
            changedSignal($transcriptionLanguage),
            changedSignal($showMenuBarIcon),
            changedSignal($menuBarClick),
            changedSignal($tuning),
            changedSignal($overlaySettings),
            changedSignal($overlayEnabled),
            changedSignal($disableThinkingForBackgroundJobs),
            changedSignal($autoCompactSuggestionsEnabled),
            changedSignal($autoCompactThreshold),
            changedSignal($compactSummaryTokens),
            changedSignal($compactKeepLastMessages),
            changedSignal($research),
            changedSignal($autoInstallPythonPackages),
            changedSignal($youtubeSubtitleLanguage),
            changedSignal($youtubeTranscriptCharLimit),
            changedSignal($customArchiveFolders),
            changedSignal($autoArchiveDays),
            changedSignal($flashcardRetention),
            changedSignal($preserveThinking),
            changedSignal($quizDifficulty),
            changedSignal($flashcardDifficulty),
            changedSignal($pythonDownloadMaxMB),
            changedSignal($downloadAllowedDomains),
            changedSignal($htmlLibraryDomains),
            changedSignal($appearance),
            changedSignal($appLanguage),
            changedSignal($modelSettings),
            changedSignal($pythonInternetEnabled),
            changedSignal($pythonMaxDownloadsPerRun),
            changedSignal($pythonDownloadTypes),
            changedSignal($setupCompleted),
            changedSignal($setupVersion),
            changedSignal($pythonSandboxTimeout),
            changedSignal($pythonMaxOutputCharacters),
            changedSignal($pythonMaxScriptVersions),
            changedSignal($workspaceResetOnArchive),
            changedSignal($defaultAnswerMode),
            changedSignal($modesWithoutThinking),
            changedSignal($backgroundProfileID),
            changedSignal($backgroundModelSource),
            changedSignal($localBackgroundModelID),
            changedSignal($energy),
            changedSignal($interfaceMode),
            changedSignal($simplifiedChatMode),
            changedSignal($explainThinking),
            changedSignal($workspaceUnusedDays),
            changedSignal($pythonPlotDpi),
            changedSignal($documentCacheDuration),
            changedSignal($flashcardAgainDelayMinutes),
            changedSignal($flashcardCardsPerResponse),
            changedSignal($titleRefinementTurns),
            changedSignal($documentImageBudget),
            changedSignal($inlineExplainRadius),
        ]
        settingsAutosaveCancellable = Publishers.MergeMany(settingsChanged)
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.saveSettings() }

        // Beim Session-Wechsel die zuvor aktive Session sofort sichern, damit die letzte
        // Sekunde (Debounce-Fenster) an Inhaltsänderungen nicht verloren geht.
        activeSessionCancellable = $activeSessionId
            .dropFirst()
            .sink { [weak self] newId in
                guard let self else { return }
                if let prev = self.lastAutosavedActiveId,
                   prev != newId,
                   let prevSession = self.sessions.first(where: { $0.id == prev }) {
                    SessionStore.shared.save(prevSession)
                }
                self.lastAutosavedActiveId = newId
                // Der Füllstand gehört zum aktiven Chat, deshalb beim Wechsel neu bewerten.
                // willSet: activeSessionId ist hier noch alt → erst danach neu bewerten.
                DispatchQueue.main.async { self.refreshCompactionHint() }
                // Telemetrie gehört zur letzten Antwort: In einem anderen (z. B. neuen) Chat
                // nicht die Werte des vorherigen zeigen. Kontextgröße bleibt (gehört zum Modell).
                if !self.isStreaming {
                    var fresh = ChatMetrics.empty
                    fresh.contextWindowSize = self.currentMetrics.contextWindowSize
                    self.currentMetrics = fresh
                }
            }
        // Profil-Änderungen (Endpunkt-URL, API-Key, Parameter, Modell) automatisch sichern.
        profilesAutosaveCancellable = $profiles
            .dropFirst()
            .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.saveSettings()
                self?.syncResearchConfiguration()
            }
    }

    func setupTerminationFlush() {
        rejectedParametersObserver = NotificationCenter.default.addObserver(
            forName: .serverRejectedParameters, object: nil, queue: .main
        ) { [weak self] note in
            let names = (note.userInfo?["names"] as? [String] ?? []).joined(separator: ", ")
            MainActor.assumeIsolated {
                self?.showTransientStatus(L("Der Server lehnt Zusatzwerte ab und hat ohne sie geantwortet: \(names)"))
            }
        }
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            for session in self.sessions {
                if session.isTemporary { self.eraseFiles(of: session) } else { SessionStore.shared.save(session) }
            }
            SettingsStore.shared.save(self.currentPersistedSettings())
            // Gehaltenes LM-Studio-Hauptmodell best-effort freigeben, damit es nicht nach dem
            // App-Ende weiter geladen bleibt. (Best-effort, da der Prozess kurz danach endet –
            // LM Studio entlädt spätestens beim Verbindungsabbau selbst.)
            if let held = self.heldMainModel {
                let manager = LMStudioModelManager.shared
                let instanceId = held.instanceId, modelId = held.modelId
                let baseURL = held.baseURL, apiKey = held.apiKey
                Task { await manager.release(instanceId: instanceId, modelId: modelId, baseURL: baseURL, apiKey: apiKey) }
            }
        }
    }

    /// Pinnt/löst einen aktiven Chat – gepinnte Chats sortieren in der Sidebar immer nach oben.
    func togglePin(id: UUID) {
        keepTemporaryChat(id: id)   // Anpinnen heißt behalten, wie beim Archivieren.
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].isPinned = !(sessions[idx].isPinned ?? false)
        SessionStore.shared.save(sessions[idx])
    }

    func archiveSession(id: UUID) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        var session = sessions.remove(at: idx)
        session.isTemporary = false   // Archivieren heißt behalten.
        archivedSessions.insert(session, at: 0)
        SessionStore.shared.archive(session)
        retireWorkspace(id)
        if sessions.isEmpty { createNewChat() }
        else if activeSessionId == id { activeSessionId = sessions[0].id }
    }
    
    /// Archiviert alle aktiven Sessions, deren letzte Aktivität älter als `autoArchiveDays` ist
    /// (einstellbar unter Erweitert, 0 = nie).
    func autoArchiveOldSessions() {
        guard autoArchiveDays > 0 else { return }
        let now = Date()
        let threshold = now.addingTimeInterval(-Double(autoArchiveDays) * 24 * 60 * 60)
        
        let toArchive = sessions.filter { session in
            // Neuen, leeren Chat nicht sofort archivieren
            if session.messages.isEmpty && (session.title == "Neuer Chat" || session.title == "New Chat") { return false }
            return session.lastActivityDate < threshold
        }
        
        for session in toArchive {
            archiveSession(id: session.id)
        }
    }

    func unarchiveSession(id: UUID) {
        guard let idx = archivedSessions.firstIndex(where: { $0.id == id }) else { return }
        let session = archivedSessions.remove(at: idx)
        sessions.insert(session, at: 0)
        SessionStore.shared.unarchive(session)
        reviveWorkspace(id)
        activeSessionId = session.id
    }

    /// Verschiebt eine archivierte Session in den Papierkorb, statt sie direkt endgültig zu löschen.
    func trashArchivedSession(id: UUID) {
        guard let idx = archivedSessions.firstIndex(where: { $0.id == id }) else { return }
        let session = archivedSessions.remove(at: idx)
        trashedSessions.insert(session, at: 0)
        SessionStore.shared.trash(session, wasArchived: true)
        retireWorkspace(id)
    }

    // MARK: - Papierkorb

    /// Stellt eine Session aus dem Papierkorb wieder her, zurück in die aktiven Chats.
    func restoreFromTrash(id: UUID) {
        guard let idx = trashedSessions.firstIndex(where: { $0.id == id }) else { return }
        let session = trashedSessions.remove(at: idx)
        sessions.insert(session, at: 0)
        SessionStore.shared.restoreFromTrash(session)
        reviveWorkspace(id)
        activeSessionId = session.id
    }

    /// Entfernt eine Session aus dem Papierkorb endgültig – ab hier gibt es kein Zurück mehr.
    func deleteTrashedSessionPermanently(id: UUID) {
        guard let idx = trashedSessions.firstIndex(where: { $0.id == id }) else { return }
        let session = trashedSessions.remove(at: idx)
        SessionStore.shared.deletePermanently(trashedSession: session)
        eraseFiles(of: session)
    }
    
    /// Leert den gesamten Papierkorb unwiderruflich.
    func emptyTrash() {
        let removed = trashedSessions
        for session in removed {
            SessionStore.shared.deletePermanently(trashedSession: session)
        }
        trashedSessions.removeAll()
        for session in removed { eraseFiles(of: session) }
    }
    
    func addCustomArchiveFolder(_ name: String) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanName.isEmpty && !customArchiveFolders.contains(cleanName) {
            customArchiveFolders.append(cleanName)
        }
    }

    /// Übernimmt die Reihenfolge der Archiv-Ordner, wie sie in der Sidebar angezeigt wird: Die Indizes
    /// von onMove beziehen sich auf die sichtbare Ordnerliste. Ordner, die nicht in
    /// `customArchiveFolders` stehen ("Sonstige"), werden durch das Verschieben aufgenommen.
    func reorderArchiveFolders(_ orderedKeys: [String]) {
        customArchiveFolders = orderedKeys
    }
    
    func deleteFolder(_ name: String) {
        customArchiveFolders.removeAll(where: { $0 == name })
        for i in 0..<archivedSessions.count {
            if archivedSessions[i].archiveFolder == name {
                archivedSessions[i].archiveFolder = nil
                SessionStore.shared.archive(archivedSessions[i]) // Zuordnung auch auf Platte lösen
            }
        }
    }
    
    func moveSessionToFolder(id: UUID, folder: String) {
        let trimmedFolder = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalFolder = trimmedFolder.isEmpty ? nil : trimmedFolder
        
        if let idx = sessions.firstIndex(where: { $0.id == id }) {
            sessions[idx].archiveFolder = finalFolder
            archiveSession(id: id)
        } else if let idx = archivedSessions.firstIndex(where: { $0.id == id }) {
            archivedSessions[idx].archiveFolder = finalFolder
            SessionStore.shared.archive(archivedSessions[idx]) // Persist
        }
    }

    /// Fach-Etikett setzen oder entfernen (leer = entfernen).
    func setSubject(id: UUID, subject: String) {
        let trimmed = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        if let idx = sessions.firstIndex(where: { $0.id == id }) {
            sessions[idx].subject = trimmed.isEmpty ? nil : trimmed
            sessions[idx].subjectSetByUser = !trimmed.isEmpty
        } else if let idx = archivedSessions.firstIndex(where: { $0.id == id }) {
            archivedSessions[idx].subject = trimmed.isEmpty ? nil : trimmed
            archivedSessions[idx].subjectSetByUser = !trimmed.isEmpty
            SessionStore.shared.save(archivedSessions[idx], archived: true)
        }
    }

    func renameSession(id: UUID, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].title = trimmed
        // Selbst gewählter Titel wird nicht mehr automatisch nachgeschärft.
        sessions[idx].titleRefined = true
    }

    func createNewChat() {
        startEmptyChat(topicId: nil)
    }

    /// Öffnet einen leeren Chat. Ein noch unbenutzter (gleiches Thema, keine Nachricht) wird
    /// wiederverwendet, sonst sammeln sich mit jedem ⌘N leere „Neuer Chat“-Zeilen an.
    func startEmptyChat(topicId: UUID?) {
        let planned = Set(topics.flatMap { $0.plan?.steps ?? [] }.compactMap(\.linkedSessionId))
        if let index = sessions.firstIndex(where: {
            $0.messages.isEmpty && $0.topicId == topicId && $0.title == "Neuer Chat" && $0.kind == nil && $0.isTemporary == createsTemporaryChats
                && $0.isPinned != true && ($0.flashcardSets ?? []).isEmpty && !planned.contains($0.id)
        }) {
            var reused = sessions.remove(at: index)
            reused.date = Date()
            reused.topicSource = nil
            reused.suggestedTopicName = nil
            reused.subject = nil
            reused.subjectSetByUser = nil
            sessions.insert(reused, at: 0)
            activeSessionId = reused.id
            if isSimplified { discardTemporaryChats { $0.id != reused.id } }
            return
        }
        let s = newEmptyChat()
        sessions.insert(s, at: 0)
        activeSessionId = s.id
        // In der schlichten Oberfläche löst ein neuer Chat den temporären ab.
        if isSimplified { discardTemporaryChats { $0.id != s.id } }
    }

    /// Verschiebt eine aktive Session in den Papierkorb. Ohne Rückfrage, weil sie sich von dort
    /// wiederherstellen lässt.
    func trashSession(id: UUID) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        if sessions[idx].isTemporary { return discardTemporaryChats { $0.id == id } }
        let session = sessions.remove(at: idx)
        trashedSessions.insert(session, at: 0)
        SessionStore.shared.trash(session, wasArchived: false)
        retireWorkspace(id)
        if sessions.isEmpty { createNewChat() }
        else if activeSessionId == id { activeSessionId = sessions[0].id }
    }

    func cancelStreaming() {
        AppLog.chat.info("Streaming abgebrochen (Nutzer)")
        // Generation rotieren: Alle verspäteten Callbacks dieser Runde (geplanter Retry, Fallback nach
        // Modell-Laden, abgebrochener Tool-Task) sind damit ungültig.
        streamGeneration = UUID()
        pendingStreamRetryTask?.cancel()
        pendingStreamRetryTask = nil
        currentStreamTask?.cancel()
        currentStreamTask = nil
        updateTimer?.cancel()
        updateTimer = nil
        // Auch die laufende Tool-Runde stoppen, damit danach kein Folge-Stream startet.
        toolExecutionTask?.cancel()
        toolExecutionTask = nil
        toolContinuationTask?.cancel()
        toolContinuationTask = nil

        // Ge pufferte Chunks vor dem Abbruch noch in die Nachricht, damit der bereits
        // gestreamte Text nicht still verworfen wird (flushBuffers wendet synchron an,
        // da cancelStreaming vom Main-Thread aufgerufen wird).
        if let ids = currentStreamIds {
            flushBuffers(sessionId: ids.sessionId, targetMsgId: ids.targetMsgId)
        }

        // Offene Aufrufe abschließen: Sonst dreht sich der Schritt weiter, und ein halb gestreamter
        // Aufruf ginge mit ungültigem JSON in die nächste Anfrage.
        if isStreaming, let id = streamingSessionId, let s = sessions.firstIndex(where: { $0.id == id }) {
            for m in sessions[s].messages.indices.suffix(4) {
                guard let calls = sessions[s].messages[m].toolCalls, calls.contains(where: { $0.result == nil }) else { continue }
                sessions[s].messages[m].toolCalls = calls.map { call in
                    guard call.result == nil else { return call }
                    var call = call
                    call.result = "Abgebrochen: Der Nutzer hat die Antwort gestoppt."
                    if !ToolArgumentRepair.isValid(call.arguments) { call.arguments = "{}" }
                    return call
                }
            }
        }

        // Nach einem Nutzer-Abbruch die nächste wartende Nachricht nicht automatisch nachreichen.
        suppressQueueAutoAdvance = true
        isStreaming = false
        suppressQueueAutoAdvance = false
        agentLoop = AgentLoop()
        contentBuffer = ""
        thinkingBuffer = ""
        currentMetrics.isPrefilling = false
        backgroundJobStatus = nil
    }
    
    // MARK: - Nachricht senden

    func addSystemMessage(text: String) {
        guard let idx = sessions.firstIndex(where: { $0.id == activeSessionId }) else { return }
        let msg = ChatMessage(id: UUID(), role: "system", content: text)
        sessions[idx].messages.append(msg)
    }

    // MARK: - Nachrichten-Queue (während laufender Generierung)

    func enqueueMessage(text: String, imageBase64: String? = nil) {
        queuedMessages.append(QueuedMessage(text: text, imageBase64: imageBase64, sessionId: activeSessionId))
    }

    func removeQueuedMessage(id: UUID) {
        queuedMessages.removeAll { $0.id == id }
    }

    func sendNextQueuedMessageIfAny() {
        // Nur Nachrichten des gerade offenen Chats nachreichen – sonst landet eine Frage im falschen Chat.
        guard let i = queuedMessages.firstIndex(where: { $0.sessionId == nil || $0.sessionId == activeSessionId }) else { return }
        let next = queuedMessages.remove(at: i)
        sendMessage(text: next.text, imageBase64: next.imageBase64)
    }

    func sendMessage(text: String, imageBase64: String? = nil, displayText: String? = nil, withoutThinking: Bool = false) {
        // YouTube-URL als komplette Nachricht → Transkript als Dokument importieren.
        // Nur wenn der Text nur aus dem Link besteht – Links mitten in Fragen gehen normal raus.
        if imageBase64 == nil, let youTube = Self.youTubeURL(in: text) {
            importYouTubeTranscript(from: youTube)
            return
        }
        // „Erklär's mir zurück“: Die Antwort wird geprüft statt normal beantwortet.
        if imageBase64 == nil, activeSession?.kind == .explainBack {
            sendExplainBackAnswer(text)
            return
        }
        agentLoop = AgentLoop()
        isUsingFallback = false
        asksWithoutThinking = withoutThinking
        guard let idx = sessions.firstIndex(where: { $0.id == activeSessionId }) else { return }
        if sessions[idx].messages.isEmpty { sessions[idx].title = String((displayText ?? text).prefix(40)) }

        let userMsgId = UUID()
        let imgID = imageBase64 != nil ? UUID() : nil
        var userMsg = ChatMessage(id: userMsgId, role: "user", content: text, imageBase64: imageBase64, imageID: imgID)
        userMsg.displayText = displayText
        sessions[idx].messages.append(userMsg)

        // Bild-zu-Text-Job hinter die aktuelle Antwort hängen, damit er nicht um Modell-Kapazität
        // konkurriert. Bis zum Einfrieren (erst beim nächsten Senden) reicht die Zeit in der Praxis aus.
        if autoImageToTextEnabled, let b64 = imageBase64 {
            // Session-ID vor dem await festhalten: Der Index ist nach dem Warten nicht mehr gültig, wenn
            // inzwischen ein Chat gelöscht oder archiviert wurde.
            let sessionId = sessions[idx].id
            Task {
                await waitUntilIdle()
                guard !Task.isCancelled else { return }
                await describeImage(sessionId: sessionId, messageId: userMsgId, base64: b64)
            }
        }

        guard let profile = activeProfile else {
            addSystemMessage(text: L("Kein aktives Endpunkt-Profil konfiguriert – bitte in den Einstellungen anlegen."))
            return
        }
        // Modell ohne Bildeingabe: erst den Text im Bild auf dem Gerät erkennen.
        if !sendsImages, let b64 = imageBase64 {
            recognizeTextThenRespond(sessionId: sessions[idx].id, messageId: userMsgId, base64: b64, profile: profile)
            return
        }
        beginResponse(inSession: idx, profile: profile)
    }

    /// Kurzer Hinweis in der Statuszeile, der von selbst verschwindet.
    func showTransientStatus(_ status: String, seconds: Double = 10) {
        backgroundJobStatus = status
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if backgroundJobStatus == status { backgroundJobStatus = nil }
        }
    }

    /// Texterkennung vor der Antwort. Die Antwort gilt in der Zeit schon als laufend: Weitere Fragen
    /// kommen in die Warteschlange, Stopp bricht ab (neue Stream-Generation).
    private func recognizeTextThenRespond(sessionId: UUID, messageId: UUID, base64: String, profile: EndpointProfile) {
        streamGeneration = UUID()
        let generation = streamGeneration
        streamingSessionId = sessionId
        isStreaming = true
        let status = L("Lese den Text im Bild …")
        backgroundJobStatus = status
        Task {
            let text = await TextRecognizer.recognize(base64: base64)
            if backgroundJobStatus == status { backgroundJobStatus = nil }
            guard generation == streamGeneration, isStreaming,
                  let sIdx = sessions.firstIndex(where: { $0.id == sessionId }),
                  let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == messageId }) else {
                if generation == streamGeneration { isStreaming = false }
                return
            }
            sessions[sIdx].messages[mIdx].recognizedText = text
            beginResponse(inSession: sIdx, profile: profile)
        }
    }

    // MARK: - Retry & Rollback (Fehler-UX)

    /// Maximale automatische Verbindungsversuche nach einem Abbruch, bevor Fallback bzw.
    /// die Fehler-Karte greifen.
    static var maxConnectionRetries: Int { Tuning.current.connectionRetries }

    /// Wiederholt eine fehlgeschlagene Antwort-Runde komplett neu: verwirft die gescheiterte
    /// Antwort (inkl. Teilinhalt und Fehler) und startet den Stream zur selben User-Nachricht
    /// mit frischem Payload (fehlgeschlagene Runden überspringen).
    func retryFailedExchange(assistantMessageId: UUID) {
        guard !isStreaming else { return }
        guard let idx = sessions.firstIndex(where: { $0.id == activeSessionId }),
              let aIdx = sessions[idx].messages.firstIndex(where: { $0.id == assistantMessageId }),
              aIdx >= 1,
              sessions[idx].messages[aIdx - 1].role == "user" else { return }

        // „Erklär's mir zurück“: dieselbe Erklärung noch einmal prüfen lassen.
        if sessions[idx].kind == .explainBack {
            let text = sessions[idx].messages[aIdx - 1].content
            sessions[idx].messages.removeSubrange((aIdx - 1)...)
            sendExplainBackAnswer(text)
            return
        }

        // Gescheiterte Antwort verwerfen – die User-Nachricht bleibt als neue Basis.
        sessions[idx].messages.removeSubrange(aIdx...)
        agentLoop = AgentLoop()
        isUsingFallback = false
        guard let profile = activeProfile else {
            addSystemMessage(text: L("Kein aktives Endpunkt-Profil konfiguriert – bitte in den Einstellungen anlegen."))
            return
        }
        beginResponse(inSession: idx, profile: profile)
    }

    /// Rollback einer fehlgeschlagenen Runde: Antwort UND User-Nachricht werden entfernt,
    /// der User-Text wird zurückgegeben (landet bearbeitbar im Eingabefeld).
    @discardableResult
    func rollbackFailedExchange(assistantMessageId: UUID) -> String? {
        guard !isStreaming else { return nil }
        guard let idx = sessions.firstIndex(where: { $0.id == activeSessionId }),
              let aIdx = sessions[idx].messages.firstIndex(where: { $0.id == assistantMessageId }),
              aIdx >= 1,
              sessions[idx].messages[aIdx - 1].role == "user" else { return nil }
        let text = sessions[idx].messages[aIdx - 1].content
        sessions[idx].messages.removeSubrange((aIdx - 1)...)
        return text
    }

    /// Setzt den Chat ab einer User-Nachricht zurück („zu einem Punkt zurückspringen"): Die
    /// Nachricht und alles danach wird entfernt, der Text landet bearbeitbar im Eingabefeld.
    /// Während einer laufenden Generierung deaktiviert (liefert nil).
    @discardableResult
    func truncateFromUserMessage(id: UUID) -> String? {
        guard !isStreaming else { return nil }
        guard let idx = sessions.firstIndex(where: { $0.id == activeSessionId }),
              let uIdx = sessions[idx].messages.firstIndex(where: { $0.id == id }),
              sessions[idx].messages[uIdx].role == "user" else { return nil }
        let text = sessions[idx].messages[uIdx].content
        sessions[idx].messages.removeSubrange(uIdx...)
        return text
    }

    /// Gemeinsame Antwort-Startlogik: Assistant-Platzhalter anlegen, Payload aus der Historie bauen,
    /// ggf. das LM-Studio-Modell laden und den Stream starten. Genutzt von sendMessage und
    /// retryFailedExchange, damit der Payload identisch aufgebaut ist.
    // MARK: - Dokumente anhängen
    func addDocument(url: URL) {
        guard let idx = sessions.firstIndex(where: { $0.id == activeSessionId }) else { return }
        
        // Eigene Kopie: Der Chat behält den Anhang, auch wenn das Original verschoben wird.
        var attachment = DocumentAttachment(url: url, status: .queued)
        let url = Self.keepAttachment(url, id: attachment.id)
        attachment = DocumentAttachment(id: attachment.id, url: url, status: .queued)
        let docMsgId = UUID()
        let docMsg = ChatMessage(id: docMsgId, role: "document", content: "", documentAttachment: attachment)
        
        sessions[idx].messages.append(docMsg)
        
        // Erst prüfen, dann lesen: Programme kommen gar nicht hinein, bei Makros oder Skripten in
        // PDFs nutzt Verso nur den Text (siehe FileInspector).
        Task {
            let finding = await Task.detached(priority: .userInitiated) { FileInspector.inspect(url) }.value
            if let finding {
                guard let s = sessions.firstIndex(where: { $0.messages.contains { $0.id == docMsgId } }),
                      let m = sessions[s].messages.firstIndex(where: { $0.id == docMsgId }) else { return }
                sessions[s].messages[m].documentAttachment?.warning = finding.message
                let readable: Set<String> = ["pdf", "doc", "docx", "ppt", "pptx", "rtf"]
                if finding.isBlocked, !readable.contains(url.pathExtension.lowercased()) || !Self.canStillRead(url) {
                    updateDocument(id: docMsgId, status: .failed, progress: 0, statusText: finding.message, extractedText: "")
                    ChatFileStore.remove(attachment.id)
                    return
                }
            }
            DocumentProcessor.shared.processDocument(url: url, documentId: docMsgId, viewModel: self, detailLevel: imageExtractionDetail)
        }
    }
    
    // Call this from DocumentProcessor to update the status
    func updateDocument(id: UUID, status: AttachmentStatus, progress: Double, statusText: String, extractedText: String, images: [String] = [], previewImageBase64: String? = nil) {
        Task { @MainActor in
            // Die Nachricht wird in jeder aktiven Session gesucht: Der Nutzer kann während der
            // Dokumentverarbeitung den Chat wechseln.
            guard let sessionIdx = sessions.firstIndex(where: { session in
                    session.messages.contains(where: { $0.id == id })
                 }),
                 let msgIdx = sessions[sessionIdx].messages.firstIndex(where: { $0.id == id }),
                 var attachment = sessions[sessionIdx].messages[msgIdx].documentAttachment else { return }

            attachment.status = status
            attachment.progress = progress
            attachment.progressText = statusText
            if !extractedText.isEmpty {
                attachment.extractedText = extractedText
            }
            if !images.isEmpty {
                attachment.extractedImagePaths = images
            }
            // Live-Vorschau des Bildes, das gerade beschrieben wird (siehe DocumentBadgeView) –
            // wird bei Abschluss/Fehler automatisch geleert statt für immer stehen zu bleiben.
            if status == .completed || status == .failed {
                attachment.currentPreviewImageBase64 = nil
            } else if let previewImageBase64 {
                attachment.currentPreviewImageBase64 = previewImageBase64
            }

            sessions[sessionIdx].messages[msgIdx].documentAttachment = attachment
            // Ein abgeschlossenes Dokument ist ein großer Kontext-Sprung – der Kompakt-Hinweis wird sofort
            // aktualisiert.
            if status == .completed {
                refreshCompactionHint()
            }
        }
    }

}
