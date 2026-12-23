import Foundation

// MARK: - Erklär's mir zurück

/// Art eines Chats. `nil` in alten Dateien heißt normaler Chat.
nonisolated enum SessionKind: String, Codable, Sendable {
    case chat
    case explainBack
}

/// Strukturierte Rückmeldung auf eine eigene Erklärung.
nonisolated struct ExplainFeedback: Codable, Equatable, Sendable {
    var correct: [String] = []
    var missing: [String] = []
    var wrong: [String] = []
    var followUp: String = ""

    /// Lücken, aus denen sich Karten machen lassen.
    var gaps: [String] { missing + wrong }

    /// Markdown für die Antwort im Chat.
    var markdown: String {
        var parts: [String] = []
        func section(_ title: String, _ items: [String]) {
            guard !items.isEmpty else { return }
            parts.append("**\(title)**\n" + items.map { "- \($0)" }.joined(separator: "\n"))
        }
        section(L("Richtig"), correct)
        section(L("Fehlt noch"), missing)
        section(L("Nicht ganz richtig"), wrong)
        if correct.isEmpty && missing.isEmpty && wrong.isEmpty {
            parts.append(L("Dazu kann ich gerade nichts Genaues sagen."))
        }
        if !followUp.isEmpty { parts.append("**\(L("Rückfrage"))** \(followUp)") }
        return parts.joined(separator: "\n\n")
    }
}

nonisolated enum ExplainBackParser {
    static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "correct": ["type": "array", "items": ["type": "string"]],
            "missing": ["type": "array", "items": ["type": "string"]],
            "wrong": ["type": "array", "items": ["type": "string"]],
            "followUp": ["type": "string"]
        ],
        "required": ["correct", "missing", "wrong", "followUp"],
        "additionalProperties": false
    ]

    /// Liest 7.6; nil, wenn kein JSON mit mindestens einem Feld darin steht (dann Freitext zeigen).
    static func feedback(from raw: String) -> ExplainFeedback? {
        guard let object = StudyPlanParser.jsonObject(in: raw) else { return nil }
        func list(_ keys: [String]) -> [String] {
            for key in keys {
                if let items = object[key] as? [Any] {
                    return Array(items.compactMap { ($0 as? String).map(StudyPlanParser.clean) }.filter { !$0.isEmpty }.prefix(8))
                }
                if let text = object[key] as? String, !text.trimmingCharacters(in: .whitespaces).isEmpty {
                    return [StudyPlanParser.clean(text)]
                }
            }
            return []
        }
        let feedback = ExplainFeedback(correct: list(["correct", "richtig"]),
                                       missing: list(["missing", "fehlt"]),
                                       wrong: list(["wrong", "falsch"]),
                                       followUp: StudyPlanParser.clean(object["followUp"] as? String ?? object["follow_up"] as? String ?? ""))
        let hasContent = !feedback.correct.isEmpty || !feedback.missing.isEmpty || !feedback.wrong.isEmpty || !feedback.followUp.isEmpty
        return hasContent ? feedback : nil
    }
}
