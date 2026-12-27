import Foundation

/// Ziele im Hauptfenster.
enum AppRoute: Equatable {
    case chat
    case settings(tab: String?)
    case archive(search: String)
    /// Archiv, direkt bei den Themen (Hinweis nach dem automatischen Archivieren).
    case archiveTopics
    case trash
    /// Themenseite.
    case topic(UUID)
    /// Bereich „Lernen“.
    case learn(LearnSection)
    /// Probeklausur.
    case exam(UUID)

    var isChat: Bool { self == .chat }

    /// Themenseite, die im Hauptbereich neben der Seitenleiste erscheint.
    var topicId: UUID? {
        if case .topic(let id) = self { return id }
        return nil
    }

    var learnSection: LearnSection? {
        if case .learn(let section) = self { return section }
        return nil
    }

    var examId: UUID? {
        if case .exam(let id) = self { return id }
        return nil
    }

    /// Chat, Themenseite, „Lernen“ und Probeklausur teilen sich das Hauptlayout mit Seitenleiste.
    var showsMainLayout: Bool { isChat || topicId != nil || learnSection != nil || examId != nil }
}

/// Bereiche von „Lernen“.
enum LearnSection: String, CaseIterable, Identifiable {
    case today, cards, mistakes, stats
    var id: String { rawValue }
    var title: String {
        switch self {
        case .today: L("Heute")
        case .cards: L("Karten")
        case .mistakes: L("Fehlerlog")
        case .stats: L("Statistik")
        }
    }
}

/// Dialoge über dem Hauptfenster (statt Sheets am Panel).
enum AppOverlay: Equatable, Identifiable {
    /// Karte bearbeiten (`cardId`) oder neu anlegen (`nil`, im Thema `topicId`).
    case cardEditor(cardId: UUID?, topicId: UUID?)
    case chatScreenshots
    /// Arbeitsordner des geöffneten Chats.
    case chatFiles
    case screenshotGallery
    /// Lernplan erstellen oder bearbeiten; `chatId`: aus diesem Chat.
    case studyPlan(topicId: UUID, edit: Bool, chatId: UUID? = nil)
    /// Probeklausur einrichten.
    case examSetup(topicId: UUID)
    /// Glossar eines Themas.
    case glossary(topicId: UUID)

    var id: String {
        switch self {
        case .cardEditor(let cardId, _): "cardEditor-\(cardId?.uuidString ?? "new")"
        case .chatScreenshots: "chatScreenshots"
        case .chatFiles: "chatFiles"
        case .screenshotGallery: "screenshotGallery"
        case .studyPlan(let topicId, let edit, let chatId): "studyPlan-\(topicId.uuidString)-\(edit)-\(chatId?.uuidString ?? "")"
        case .examSetup(let topicId): "examSetup-\(topicId.uuidString)"
        case .glossary(let topicId): "glossary-\(topicId.uuidString)"
        }
    }
}

extension ChatViewModel {
    /// Wechselt das Ziel im Fenster und merkt sich das vorherige für „Zurück“.
    func navigate(to target: AppRoute) {
        guard target != route, !isSimplified || target.isAvailableWhenSimplified else { return }
        overlay = nil
        // Einstellungen → Einstellungen (anderer Reiter) ersetzt nur den Eintrag.
        if case .settings = target, case .settings = route {
            route = target
            return
        }
        // Lernen → Lernen (anderer Bereich) ebenso.
        if case .learn = target, case .learn = route {
            route = target
            return
        }
        routeHistory.append(route)
        if routeHistory.count > 20 { routeHistory.removeFirst(routeHistory.count - 20) }
        route = target
    }

    /// Zurück zum vorherigen Ziel; ohne Verlauf zurück zum Chat.
    func goBack() {
        if case .settings = route { saveSettings(); settingsScroll = nil }
        overlay = nil
        route = routeHistory.popLast() ?? .chat
    }

    /// Beschriftung für „Zurück“, je nachdem, wohin es geht.
    var backTitle: String {
        switch routeHistory.last ?? .chat {
        case .chat: L("Zurück zum Chat")
        case .archive, .archiveTopics: L("Zurück zum Archiv")
        case .trash: L("Zurück zum Papierkorb")
        case .settings: L("Zurück zu den Einstellungen")
        case .topic: L("Zurück zum Thema")
        case .learn: L("Zurück zum Lernen")
        case .exam: L("Zurück zur Probeklausur")
        }
    }

    func openSettings(tab: String? = nil) { navigate(to: .settings(tab: tab)) }

    /// ⌘, schaltet die Einstellungen um: offen → zurück, sonst öffnen.
    func toggleSettings() {
        if case .settings = route { goBack() } else { openSettings() }
    }

    func showChat() {
        overlay = nil
        routeHistory.removeAll()
        route = .chat
    }
}
