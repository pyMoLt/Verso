import Foundation
import os

/// Feinwerte. Jeder steht in den Einstellungen dort, wo er hingehört.
nonisolated struct Tuning: Codable, Equatable, Sendable {
    // Werkzeuge
    var callsPerRound = 4
    var readFileCharacters = 12_000
    var workspaceLimitMB = 500
    // Bilder
    var modelImageSide = 900
    var imagesPerSearch = 6
    var imagesPerPage = 3
    // Karten
    var imageCardsPerChat = 3
    var trashDays = 30
    // Verbindung
    var connectionCheckMinutes = 5
    var connectionRetries = 2
    // Startseite und Menüleiste
    var startPageChats = 3
    var startPageTopics = 4
    var freshChatMinutes = 30
    var overviewTiles: [OverviewItem] = OverviewItem.defaultTiles
    var overviewRecentChats = 3
    /// Das Overlay hat seine Kachel schon einmal bekommen.
    var hasOverlayTile = true
    var panelPlace: PanelPlace = .remembered

    static let ranges: [String: ClosedRange<Int>] = [
        "callsPerRound": 1...12, "readFileCharacters": 2_000...60_000, "workspaceLimitMB": 50...5_000,
        "modelImageSide": 400...2_000, "imagesPerSearch": 1...12, "imagesPerPage": 1...8,
        "imageCardsPerChat": 0...20, "trashDays": 1...365, "connectionCheckMinutes": 1...60, "connectionRetries": 0...5,
        "startPageChats": 0...8, "startPageTopics": 0...12, "freshChatMinutes": 5...1_440, "overviewRecentChats": 0...8,
    ]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func number(_ key: CodingKeys, _ standard: Int) -> Int {
            let value = (try? c.decodeIfPresent(Int.self, forKey: key)) ?? standard
            guard let range = Self.ranges[key.stringValue] else { return value }
            return min(max(value, range.lowerBound), range.upperBound)
        }
        callsPerRound = number(.callsPerRound, 4)
        readFileCharacters = number(.readFileCharacters, 12_000)
        workspaceLimitMB = number(.workspaceLimitMB, 500)
        modelImageSide = number(.modelImageSide, 900)
        imagesPerSearch = number(.imagesPerSearch, 6)
        imagesPerPage = number(.imagesPerPage, 3)
        imageCardsPerChat = number(.imageCardsPerChat, 3)
        trashDays = number(.trashDays, 30)
        connectionCheckMinutes = number(.connectionCheckMinutes, 5)
        connectionRetries = number(.connectionRetries, 2)
        startPageChats = number(.startPageChats, 3)
        startPageTopics = number(.startPageTopics, 4)
        freshChatMinutes = number(.freshChatMinutes, 30)
        overviewRecentChats = number(.overviewRecentChats, 3)
        panelPlace = (try? c.decodeIfPresent(PanelPlace.self, forKey: .panelPlace)) ?? .remembered
        let tiles = ((try? c.decodeIfPresent([String].self, forKey: .overviewTiles)) ?? []).compactMap(OverviewItem.init(rawValue:))
        overviewTiles = tiles.count == 3 && Set(tiles).count == 3 ? tiles : OverviewItem.defaultTiles
        // Einmalig: Das Overlay kommt an die Stelle von „Vorlesen“, in der Standardbelegung zwischen Screenshot und Mini-Chat.
        hasOverlayTile = true
        if (try? c.decodeIfPresent(Bool.self, forKey: .hasOverlayTile)) ?? false == false, !overviewTiles.contains(.overlay) {
            if let index = overviewTiles.firstIndex(of: .readAnswer) { overviewTiles[index] = .overlay }
            else if overviewTiles == [.screenshot, .mini, .newChat] { overviewTiles = OverviewItem.defaultTiles }
        }
    }

    /// Gilt überall, auch außerhalb des Hauptthreads (Werkzeuge, Recherche).
    static var current: Tuning {
        get { box.withLock { $0 } }
        set { box.withLock { $0 = newValue } }
    }
    private static let box = OSAllocatedUnfairLock(initialState: Tuning())
}

/// Wo Übersicht und Mini-Chat aufgehen.
nonisolated enum PanelPlace: String, Codable, CaseIterable, Identifiable, Sendable {
    case remembered, icon
    var id: String { rawValue }
    var title: String {
        switch self {
        case .remembered: L("Letzte Stelle")
        case .icon: L("Unter dem Symbol")
        }
    }
}

/// Was die Übersicht anbietet. Drei davon stehen als große Kacheln, der Rest als Zeilen darunter.
nonisolated enum OverviewItem: String, Codable, CaseIterable, Identifiable, Sendable {
    case screenshot, overlay, mini, newChat, clipboard, selection, learn, readAnswer
    var id: String { rawValue }
    static let defaultTiles: [OverviewItem] = [.screenshot, .overlay, .mini]

    var title: String {
        switch self {
        case .screenshot: L("Screenshot")
        case .overlay: L("Overlay")
        case .mini: L("Mini-Chat")
        case .newChat: L("Neuer Chat")
        case .clipboard: L("Zwischenablage erklären")
        case .selection: L("Auswahl erklären")
        case .learn: L("Lernen")
        case .readAnswer: L("Antwort vorlesen")
        }
    }

    /// Kurz genug für eine Kachel.
    var shortTitle: String {
        switch self {
        case .clipboard: L("Zwischenablage")
        case .selection: L("Auswahl")
        case .readAnswer: L("Vorlesen")
        default: title
        }
    }

    var symbol: String {
        switch self {
        case .screenshot: "camera.viewfinder"
        case .overlay: "viewfinder"
        case .mini: "macwindow.on.rectangle"
        case .newChat: "square.and.pencil"
        case .clipboard: "doc.on.clipboard"
        case .selection: "text.magnifyingglass"
        case .learn: "rectangle.on.rectangle.angled"
        case .readAnswer: "speaker.wave.2"
        }
    }

    var hotkey: HotkeyAction? {
        switch self {
        case .screenshot: .screenshot
        case .overlay: .overlay
        case .mini: .miniWindow
        case .newChat: .newChat
        case .clipboard: .explainClipboard
        case .selection: .explainSelection
        case .readAnswer: .readAnswer
        case .learn: nil
        }
    }
}
