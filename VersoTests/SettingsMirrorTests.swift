import XCTest
@testable import Verso

/// Jede gespeicherte Einstellung hat ihren Platz auf genau einer Seite, und ihr Bedienelement steht dort wirklich.
/// Ein neues Feld ohne Platz fällt hier auf, ebenso eine Einstellung, die beim Umbau verloren geht.
@MainActor
final class SettingsMirrorTests: XCTestCase {
    /// Ansichten, aus denen eine Seite besteht.
    private static let files: [SettingsTab: [String]] = [
        .appearance: ["AppearanceTabView"], .hotkeys: ["HotkeysTabView"],
        .serverAndAI: ["ServerAndAITabView", "AnswerModeSection", "HelperModelsSection"], .models: ["ModelsTabView"],
        .readAloud: ["SpeechSettingsViews", "VoiceGalleryView"], .transcription: ["TranscriptionSettingsView"],
        .learning: ["LearningModeTabView"], .search: ["SearchTabView", "SearXNGCatalogView"],
        .toolsAndMCP: ["ToolsAndMCPTabView", "MCPServersView"], .overlay: ["OverlaySettingsView"], .energy: ["EnergyTabView"],
        .advancedAndData: ["AdvancedAndDataTabView", "WorkspaceStorageSection", "StorageLocationsSection"],
    ]

    /// Feld → Seite. Heißt das Bedienelement im Code anders als das Feld, steht der Name dahinter.
    private static let settings: [String: (SettingsTab, String?)] = [
        "appLanguage": (.appearance, nil), "appTheme": (.appearance, nil), "chatFontSize": (.appearance, nil), "isMenuBarApp": (.appearance, nil),
        "showMenuBarIcon": (.appearance, nil), "appearance": (.appearance, nil), "alwaysOnTop": (.appearance, nil), "colorFieldFollowsTopic": (.appearance, nil),
        "menuBarClick": (.appearance, nil), "interfaceMode": (.appearance, nil), "simplifiedChatMode": (.appearance, nil),
        "hotkeys": (.hotkeys, nil),
        "profiles": (.serverAndAI, nil), "activeProfileID": (.serverAndAI, nil), "fallbackProfileID": (.serverAndAI, nil), "defaultAnswerMode": (.serverAndAI, nil),
        "modesWithoutThinking": (.serverAndAI, nil), "explainThinking": (.serverAndAI, nil), "backgroundProfileID": (.serverAndAI, nil),
        "backgroundModelSource": (.serverAndAI, nil), "localBackgroundModelID": (.serverAndAI, nil), "keepMultipleImagesInHistory": (.serverAndAI, nil),
        "titleRefinementTurns": (.serverAndAI, nil),
        "modelSettings": (.models, nil), "preserveThinking": (.models, nil),
        "readAloudEnabled": (.readAloud, nil), "readAloud": (.readAloud, "readAloudSettings"),
        "transcriptionEnabled": (.transcription, nil), "transcriptionUnloadPolicy": (.transcription, nil), "transcriptionModel": (.transcription, nil), "transcriptionLanguage": (.transcription, nil),
        "learningStyle": (.learning, nil), "customPrompts": (.learning, nil), "quizDifficulty": (.learning, nil), "flashcardDifficulty": (.learning, nil),
        "flashcardRetention": (.learning, nil), "flashcardAgainDelayMinutes": (.learning, nil), "flashcardCardsPerResponse": (.learning, nil), "reminderEnabled": (.learning, nil),
        "reminderMinutes": (.learning, nil), "autoAssignTopics": (.learning, nil), "autoGlossary": (.learning, nil), "recentTopicSlots": (.learning, nil),
        "topicArchiveAfterExamDays": (.learning, nil), "topicArchiveInactiveDays": (.learning, nil),
        "searchEnabled": (.search, nil), "searxngURL": (.search, "searxngServers"), "searxngServers": (.search, nil), "activeSearXNGServerID": (.search, nil),
        "maxBrowseCharacters": (.search, nil), "documentCacheDuration": (.search, nil), "research": (.search, nil),
        "maxToolRounds": (.toolsAndMCP, nil), "toolStates": (.toolsAndMCP, nil), "autoInstallPythonPackages": (.toolsAndMCP, nil), "pythonDownloadMaxMB": (.toolsAndMCP, nil),
        "pythonInternetEnabled": (.toolsAndMCP, nil), "pythonMaxDownloadsPerRun": (.toolsAndMCP, nil), "pythonDownloadTypes": (.toolsAndMCP, nil), "downloadAllowedDomains": (.toolsAndMCP, nil),
        "htmlLibraryDomains": (.toolsAndMCP, nil), "pythonSandboxTimeout": (.toolsAndMCP, nil), "pythonMaxOutputCharacters": (.toolsAndMCP, nil), "pythonPlotDpi": (.toolsAndMCP, nil),
        "mcpEnabled": (.toolsAndMCP, "feature: .mcp"), "mcpServers": (.toolsAndMCP, nil),
        "overlay": (.overlay, "overlaySettings"), "overlayEnabled": (.overlay, nil),
        "energy": (.energy, nil),
        "autoLabelingEnabled": (.advancedAndData, nil), "autoImageToTextEnabled": (.advancedAndData, nil), "disableThinkingForBackgroundJobs": (.advancedAndData, nil),
        "imageExtractionDetail": (.advancedAndData, nil), "extractImagesFromPDF": (.advancedAndData, nil), "autoCompactSuggestionsEnabled": (.advancedAndData, nil),
        "autoCompactThreshold": (.advancedAndData, nil), "compactSummaryTokens": (.advancedAndData, nil), "compactKeepLastMessages": (.advancedAndData, nil),
        "autoArchiveDays": (.advancedAndData, nil), "connectionWatchEnabled": (.advancedAndData, nil), "connectionWatchSystemNotices": (.advancedAndData, nil),
        "youtubeSubtitleLanguage": (.advancedAndData, nil), "youtubeTranscriptCharLimit": (.advancedAndData, nil), "workspaceResetOnArchive": (.advancedAndData, nil),
        "workspaceUnusedDays": (.advancedAndData, nil), "documentImageBudget": (.advancedAndData, nil), "inlineExplainRadius": (.advancedAndData, nil),
        "tuning": (.appearance, nil),
    ]

    /// Diese Schalter sitzen in der gemeinsamen Karte oben auf der Seite (`SettingsTab.feature`).
    private static let headSwitches: [String: Feature] = ["searchEnabled": .research, "readAloudEnabled": .readAloud, "transcriptionEnabled": .transcription, "overlayEnabled": .overlay]

    /// Merker und Werte ohne eigenes Bedienelement in den Einstellungen.
    private static let withoutControl: Set<String> = [
        "hotkeyDefaultsVersion", "modelSettingsMigrated", "audioIntroduced", "menuOverviewIntroduced", "setupCompleted", "setupVersion", "customArchiveFolders",
        "topicSortOrder",            // Sortierung in der Themenliste
        "pythonMaxScriptVersions",   // alte Grenze, heute über „Obergrenze je Chat“
    ]

    private static let research: [String: SettingsTab] = [
        "enabledSources": .search, "resultsPerSource": .search, "fullTextPages": .search, "fetchTimeout": .search, "maxDownloadMB": .search, "passageChars": .search,
        "maxPassages": .search, "maxPassagesPerSource": .search, "tokenBudget": .search, "rerankerMode": .serverAndAI, "rerankerPlace": .serverAndAI, "localReranker": .serverAndAI,
        "rerankerModel": .serverAndAI, "rerankerProfileID": .serverAndAI, "rerankerTimeout": .search, "rerankerWindow": .search, "wikipediaLanguage": .search,
        "stackExchangeSites": .search, "exaMinWebResults": .search, "trustedDomains": .search, "goodDomains": .search, "blockedDomains": .search, "cacheMinutes": .search,
        "imagesEnabled": .search, "apiContactEmail": .search, "searxngTimeout": .search, "sourceBudgetSeconds": .search, "earlyFinishHits": .search, "sourcePauseMinutes": .search,
    ]

    private static let tuning: [String: SettingsTab] = [
        "callsPerRound": .toolsAndMCP, "readFileCharacters": .toolsAndMCP, "workspaceLimitMB": .advancedAndData, "modelImageSide": .serverAndAI, "imagesPerSearch": .search,
        "imagesPerPage": .search, "imageCardsPerChat": .learning, "trashDays": .learning, "connectionCheckMinutes": .advancedAndData, "connectionRetries": .advancedAndData,
        "startPageChats": .appearance, "startPageTopics": .appearance, "freshChatMinutes": .appearance, "overviewTiles": .appearance, "overviewRecentChats": .appearance, "panelPlace": .appearance,
    ]

    private let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Verso/Views/Settings")

    private func source(_ tab: SettingsTab) throws -> String {
        try (Self.files[tab] ?? []).map { try String(contentsOf: folder.appendingPathComponent($0 + ".swift"), encoding: .utf8) }.joined(separator: "\n")
    }

    private func fields(_ value: Any) -> [String] { Mirror(reflecting: value).children.compactMap(\.label) }

    private func check(_ value: Any, _ places: [String: SettingsTab], without: Set<String> = [], _ name: String) throws {
        let names = Set(fields(value))
        XCTAssertEqual(names.subtracting(places.keys).subtracting(without), [], "\(name): ohne Platz in den Einstellungen")
        XCTAssertEqual(Set(places.keys).subtracting(names), [], "\(name): gibt es nicht mehr")
        for (field, tab) in places { XCTAssertTrue(try source(tab).contains(field), "\(name).\(field) hat auf „\(tab.title)“ kein Bedienelement") }
    }

    func testEverySettingHasOnePlace() throws {
        let names = Set(fields(PersistedSettings.defaults))
        XCTAssertEqual(names.subtracting(Self.settings.keys).subtracting(Self.withoutControl), [], "Ohne Platz in den Einstellungen")
        XCTAssertEqual(Set(Self.settings.keys).union(Self.withoutControl).subtracting(names), [], "Gibt es nicht mehr")
        for (field, (tab, control)) in Self.settings {
            if let feature = Self.headSwitches[field] { XCTAssertEqual(tab.feature, feature, field); continue }
            XCTAssertTrue(try source(tab).contains(control ?? field), "\(field) hat auf „\(tab.title)“ kein Bedienelement")
        }
    }

    func testNestedSettingsHaveOnePlace() throws {
        // `exaResults` war nie einstellbar, die Fassung der Quellenliste ist nur ein Merker.
        try check(ResearchSettings(), Self.research, without: ["exaResults", "sourceDefaultsVersion"], "research")
        try check(Tuning(), Self.tuning, without: ["hasOverlayTile"], "tuning")
        try check(ReadAloudSettings(), Dictionary(uniqueKeysWithValues: fields(ReadAloudSettings()).map { ($0, SettingsTab.readAloud) }), "readAloud")
        try check(EnergySettings(), Dictionary(uniqueKeysWithValues: fields(EnergySettings()).map { ($0, SettingsTab.energy) }), "energy")
        // Ob das Overlay vorliest, denkt und Ähnliches; die Fensterlage merkt es sich selbst.
        let shown = ["speaksAnswers", "thinks", "image", "explainTarget", "fitsWindow", "showsSentence", "skipsSmallPrint", "autoScroll"]
        let own = Set(fields(OverlaySettings())).subtracting(shown)
        try check(OverlaySettings(), Dictionary(uniqueKeysWithValues: shown.map { ($0, SettingsTab.overlay) }), without: own, "overlay")
        XCTAssertLessThanOrEqual(own.count, 4, "\(own)")
    }

    /// Was die Suche vor dem Zusammenlegen fand, findet sie weiter, und auf der Seite, zu der es gehört.
    func testKnownSettingsStayFindable() throws {
        let list = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("SettingsTitles.txt"), encoding: .utf8)
        let known = Set(SettingsSearchIndex.entries.map { "\($0.tab)\t\($0.title)" })
        let lines = list.split(separator: "\n").map { $0.replacingOccurrences(of: "\\n", with: "\n") }
        XCTAssertGreaterThan(lines.count, 170)
        for line in lines { XCTAssertTrue(known.contains(line), "Nicht mehr zu finden: \(line)") }
    }

    func testSearchLeadsToExistingPlaces() throws {
        for entry in SettingsSearchIndex.entries {
            let tab = try XCTUnwrap(SettingsTab.resolve(entry.tab), entry.tab)
            guard let section = entry.section else { continue }
            XCTAssertTrue(try source(tab).contains("L(\"\(section)\")"), "Abschnitt „\(section)“ fehlt auf „\(tab.title)“")
        }
        let shown = Set(SettingsSearchIndex.entries.compactMap { SettingsTab.resolve($0.tab) })
        XCTAssertEqual(shown, Set(SettingsTab.allCases))
    }

    func testTabsAndOldNames() {
        XCTAssertEqual(SettingsTab.allCases.count, 12)
        XCTAssertEqual(SettingsGroup.allCases.flatMap(\.allSections).count, 12)
        XCTAssertEqual(Set(SettingsGroup.allCases.flatMap(\.allSections)), Set(SettingsTab.allCases))
        for (old, tab) in [("Endpoints", SettingsTab.serverAndAI), ("Model", .serverAndAI), ("Tools", .toolsAndMCP), ("MCP", .toolsAndMCP), ("Features", .toolsAndMCP),
                           ("Data", .advancedAndData), ("Advanced", .advancedAndData), ("Search", .search), ("models", .models)] {
            XCTAssertEqual(SettingsTab.resolve(old), tab, old)
        }
        XCTAssertNil(SettingsTab.resolve("gibtsnicht"))
    }

    /// Zugeklappt, bis jemand sie öffnet.
    func testAdvancedSectionsStartCollapsed() throws {
        for tab in SettingsTab.allCases { XCTAssertFalse(try source(tab).contains("isInitiallyExpanded: true"), tab.title) }
        let helpers = try String(contentsOf: folder.appendingPathComponent("SettingsHelpers.swift"), encoding: .utf8)
        XCTAssertTrue(helpers.contains("isInitiallyExpanded: Bool = false"))
        for file in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            XCTAssertFalse(try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8).contains("LazyVGrid("), file)
        }
    }
}
