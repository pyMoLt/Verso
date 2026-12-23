import Foundation

/// Arbeitsweise einer Antwort: Wer entscheidet den nächsten Schritt?
nonisolated enum AnswerMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Das Modell nutzt Werkzeuge selbst und mehrfach.
    case agentic
    /// Die App führt feste Schritte aus, das Modell füllt je Schritt eine Sache. Für kleine Modelle.
    case guided
    /// Nur Text: keine Grafiken, keine Websuche, kein Python.
    case textOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .agentic: L("Agentisch")
        case .guided: L("Geführt")
        case .textOnly: L("Nur Text")
        }
    }

    var explanation: String {
        switch self {
        case .agentic: L("Das Modell nutzt Werkzeuge selbst: rechnen, zeichnen, suchen, Dateien bearbeiten. Für Modelle ab etwa 30 Milliarden Parametern.")
        case .guided: L("Verso gibt die Schritte vor, das Modell füllt sie. Grafiken, Websuche und Quiz gehen auch mit kleinen Modellen.")
        case .textOnly: L("Nur Erklärungen, sofort und ohne Zusatzschritte. Formeln, Tabellen und Diagramme aus Text bleiben.")
        }
    }

    var symbol: String {
        switch self {
        case .agentic: "wand.and.sparkles"
        case .guided: "signpost.right"
        case .textOnly: "text.alignleft"
        }
    }
}
