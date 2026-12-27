import SwiftUI

/// Umfang der Oberfläche.
nonisolated enum InterfaceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Alles: Themen, Karten, Lernpläne, Overlay.
    case full
    /// Nur Chat und Screenshot, mit allen Werkzeugen.
    case simplified
    var id: String { rawValue }

    var title: String {
        switch self {
        case .full: L("Vollständig")
        case .simplified: L("Schlicht")
        }
    }

    var symbol: String {
        switch self {
        case .full: "square.grid.2x2"
        case .simplified: "bubble.left"
        }
    }

    var explanation: String {
        switch self {
        case .full: L("Mit Themen, Karteikarten, Lernplänen und Overlay.")
        case .simplified: L("Nur Chat und Screenshot, mit allen Werkzeugen. Themen und Karten bleiben erhalten und sind beim Zurückschalten wieder da.")
        }
    }
}

/// Was in der schlichten Oberfläche mit neuen Chats geschieht.
nonisolated enum SimplifiedChatMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case save, temporary
    var id: String { rawValue }

    var title: String {
        switch self {
        case .save: L("Speichern")
        case .temporary: L("Temporär")
        }
    }

    var symbol: String {
        switch self {
        case .save: "tray.and.arrow.down"
        case .temporary: "clock.badge.xmark"
        }
    }

    var explanation: String {
        switch self {
        case .save: L("Chats erscheinen links in der Liste und bekommen im Hintergrund ihr Thema.")
        case .temporary: L("Chats werden nicht gespeichert und verschwinden beim Schließen des Fensters, außer du sicherst sie.")
        }
    }
}

extension EnvironmentValues {
    /// Schlichte Oberfläche: Ansichten lassen Lernen, Themen und Karten weg.
    @Entry var isSimplified = false
}

extension AppRoute {
    /// Lernbereich, Themenseiten und Probeklausuren gibt es nur in der vollständigen Oberfläche.
    var isAvailableWhenSimplified: Bool {
        switch self {
        case .chat, .settings, .archive, .trash: true
        case .archiveTopics, .topic, .learn, .exam: false
        }
    }
}
